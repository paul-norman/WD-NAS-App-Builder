"""
The Stealth Browser fetch method: each check asks the API for the page's
HTML once its JavaScript has run (a fresh load, never its cache), then for a
screenshot of the whole page (a second load: the API takes them separately).

What it can't do, as the API has no DevTools connection: browser steps, the
visual selector, running a watch's own JavaScript and the restock
processor's in-stock check. The first and third fail the check (with why)
rather than quietly checking a different page; the others are just missing.
"""
import asyncio
import hashlib
import io
import os

from loguru import logger

from changedetectionio.plugin_api import Fetcher, Non200ErrorCodeReceived

# How long the API may take beyond the page's own load (bot challenges,
# cookie banners, the wait), in seconds
API_EXTRA_TIME = 90
# The API's own limits: its page load time-out and extra wait (ms)
API_MAX_TIMEOUT = 120000
API_MAX_WAIT = 30000
# Tallest screenshot kept (as changedetection.io's own browser fetchers)
SCREENSHOT_MAX_HEIGHT = int(os.getenv("SCREENSHOT_MAX_HEIGHT", 20000))
# JPEG quality of screenshots (changedetection.io's own default)
JPEG_QUALITY = 40


class StealthBrowserError(Exception):
    """A check that failed in the Stealth Browser, with why."""


class fetcher(Fetcher):
    """
    Loads pages through the Stealth Browser's API (see the module's
    docstring).
    """

    fetcher_description = "Stealth Browser (Chrome, stealthed)"
    supports_screenshots = True
    supports_pdf = True

    def __init__(
        self, proxy_override=None, custom_browser_connection_url=None,
        **kwargs
    ):
        """
        Sets the fetcher up for one check.

        :param str  proxy_override:                The watch's proxy (the
                                                   API has its own instead)
        :param str  custom_browser_connection_url: Unused (no DevTools)
        :param dict kwargs:                        changedetection.io's
                                                   others (screenshot_format)
        """
        super().__init__(**kwargs)
        self.proxy_override = proxy_override
        self.api_url = os.getenv("STEALTH_BROWSER_URL", "").rstrip("/")
        self.api_token = os.getenv("STEALTH_BROWSER_TOKEN", "")

    async def run(
        self,
        fetch_favicon=True,
        current_include_filters=None,
        empty_pages_are_a_change=False,
        ignore_status_codes=False,
        is_binary=False,
        request_body=None,
        request_headers=None,
        request_method=None,
        screenshot_format=None,
        timeout=None,
        url=None,
        watch_uuid=None,
    ):
        """
        Fetches the page (off the event loop: the API is called with
        requests, which blocks).

        :param bool fetch_favicon:            Unused
        :param list current_include_filters:  Unused
        :param bool empty_pages_are_a_change: An empty page isn't an error
        :param bool ignore_status_codes:      Error statuses aren't errors
        :param bool is_binary:                A PDF watch
        :param str  request_body:             The body to send, or None
        :param dict request_headers:          Headers to send
        :param str  request_method:           GET, POST...
        :param str  screenshot_format:        Unused (set at __init__)
        :param int  timeout:                  The page's time-out (seconds)
        :param str  url:                      The page
        :param str  watch_uuid:               The watch

        :raises Exception: When the check fails (its message says why)
        """
        await asyncio.get_running_loop().run_in_executor(
            None,
            lambda: self._fetch(
                url,
                timeout or 45,
                dict(request_headers or {}),
                request_body,
                (request_method or "GET").upper(),
                empty_pages_are_a_change,
                ignore_status_codes,
                is_binary,
                watch_uuid,
            ),
        )

    def _request(self, payload, timeout):
        """
        Asks the API for something (POST / with JSON).

        :param dict payload: The request (url, format and options)
        :param int  timeout: Seconds to wait for its answer

        :return: requests' response (a 200)

        :raises StealthBrowserError: When it can't be reached or refuses
        """
        import requests

        try:
            response = requests.post(
                f"{self.api_url}/",
                json=payload,
                headers={"Authorization": f"Bearer {self.api_token}"},
                timeout=timeout,
            )
        except requests.RequestException as error:
            raise StealthBrowserError(
                f"The Stealth Browser isn't answering at {self.api_url} - "
                f"is it running? ({type(error).__name__})"
            ) from error

        if response.status_code == 200:
            return response

        message = response.text.strip()[:300]

        if response.status_code == 401 and message.startswith("Unauthorised"):
            raise StealthBrowserError(
                "The Stealth Browser refused the app's token: choose it "
                "again on the app's page"
            )

        reasons = {
            401: "the site asks for a login",
            413: "the file is too large",
            415: "a download can't be shown",
            422: "an unreadable PDF",
            502: "the page could not be loaded",
            504: "the page took too long to load",
        }
        reason = reasons.get(response.status_code, "it failed")

        raise StealthBrowserError(
            f"Stealth Browser: {reason} ({response.status_code}: {message})"
        )

    def _fetch(
        self, url, timeout, headers, body, method, empty_pages_are_a_change,
        ignore_status_codes, is_binary, watch_uuid
    ):
        """
        Fetches the page: its HTML (or a PDF's bytes), then a screenshot.

        :param str  url:                      The page
        :param int  timeout:                  Its time-out (seconds)
        :param dict headers:                  Headers to send
        :param str  body:                     The body to send, or None
        :param str  method:                   GET, POST...
        :param bool empty_pages_are_a_change: An empty page isn't an error
        :param bool ignore_status_codes:      Error statuses aren't errors
        :param bool is_binary:                A PDF watch
        :param str  watch_uuid:               The watch

        :raises Exception: When the check fails (its message says why)
        """
        if not self.api_url:
            raise StealthBrowserError("No Stealth Browser is set up")

        if self.browser_steps:
            raise StealthBrowserError(
                "Browser steps need a browser the app drives itself (Chrome "
                "DevTools): the Stealth Browser can't run them"
            )

        if (self.webdriver_js_execute_code or "").strip():
            raise StealthBrowserError(
                "Running the watch's own JavaScript needs a browser the app "
                "drives itself (Chrome DevTools): the Stealth Browser can't"
            )

        if self.proxy_override:
            logger.info(
                f"Watch {watch_uuid}: the Stealth Browser uses its own proxy "
                "setting, not the watch's"
            )

        wait = int(os.getenv("WEBDRIVER_DELAY_BEFORE_CONTENT_READY", 5))
        wait += int(self.render_extract_delay or 0)
        # Each load of the page, as the API takes it
        page = {
            "url": url,
            "timeout": min(int(timeout) * 1000, API_MAX_TIMEOUT),
            "wait": min(wait * 1000, API_MAX_WAIT),
        }

        if headers:
            page["headers"] = headers

        if method != "GET":
            page["method"] = method

            if body is not None:
                page["data"] = body

        wait_for = int(timeout) + wait + API_EXTRA_TIME
        response = self._request(
            dict(page, format="source", fresh=1), wait_for
        )

        if response.headers.get("X-Blocked") == "yes":
            raise StealthBrowserError(
                "The page is still behind a bot check: the Stealth Browser "
                "couldn't get past it"
            )

        self._check_final_url(response.headers.get("X-Final-Url", ""), url)

        status = int(response.headers.get("X-Upstream-Status") or 200)
        raw = response.content
        content_type = response.headers.get("Content-Type", "")

        if "charset=" not in content_type.lower():
            response.encoding = "utf-8"

        text = response.text
        self.headers = {
            "Content-Type": content_type,
            "X-Final-Url": response.headers.get("X-Final-Url", url),
        }
        self.status_code = status

        if not raw.strip() and not empty_pages_are_a_change:
            raise StealthBrowserError(
                f"The page was empty (status {status})"
            )

        if status != 200 and not ignore_status_codes:
            raise Non200ErrorCodeReceived(
                url=url, status_code=status, page_html=text
            )

        # (as changedetection.io's own fetchers: a PDF watch's content is its
        # checksum, its text is read from raw_content)
        self.content = hashlib.md5(raw).hexdigest() if is_binary else text
        self.raw_content = raw

        if "pdf" in content_type.lower() or is_binary:
            return

        self.screenshot = self._screenshot(page, wait_for, watch_uuid)

    def _check_final_url(self, final_url, url):
        """
        Refuses a page that redirected somewhere the app may not fetch (a
        local address, unless allowed on the app's page) - as
        changedetection.io checks each redirect itself.

        :param str final_url: Where the page ended up
        :param str url:       The page asked for

        :raises StealthBrowserError: When it's somewhere not allowed
        """
        if not final_url or final_url == url:
            return

        from changedetectionio.validate_url import is_fetch_url_allowed

        allowed, reason = is_fetch_url_allowed(final_url)

        if not allowed:
            raise StealthBrowserError(f"Redirect blocked: {reason}")

    def _screenshot(self, page, wait_for, watch_uuid):
        """
        A screenshot of the whole page, as changedetection.io keeps them:
        JPEG for text watches, PNG for visual ones - cut to the tallest kept.

        :param dict page:       The page's load, as the API takes it
        :param int  wait_for:   Seconds to wait for the API
        :param str  watch_uuid: The watch

        :return: The image's bytes, or None if it failed (a text watch is
                 still checked)

        :raises StealthBrowserError: When a visual watch gets none
        """
        visual = (self.screenshot_format or "JPEG").upper() == "PNG"

        try:
            png = self._request(
                dict(page, format="screenshot", fullPage=1), wait_for
            ).content

            return self._convert(png, visual)
        except Exception as error:
            if visual:
                raise StealthBrowserError(
                    f"No screenshot of the page: {error}"
                ) from error

            logger.warning(f"Watch {watch_uuid}: no screenshot: {error}")

            return None

    def _convert(self, png, visual):
        """
        A screenshot as changedetection.io keeps it.

        :param bytes png:    The API's PNG
        :param bool  visual: A visual watch's (PNG), else JPEG

        :return: The image's bytes
        """
        from PIL import Image

        with Image.open(io.BytesIO(png)) as image:
            if visual and image.height <= SCREENSHOT_MAX_HEIGHT:
                return png

            if image.height > SCREENSHOT_MAX_HEIGHT:
                image = image.crop((0, 0, image.width, SCREENSHOT_MAX_HEIGHT))

            out = io.BytesIO()

            if visual:
                image.save(out, format="PNG")
            else:
                image.convert("RGB").save(
                    out, format="JPEG", quality=JPEG_QUALITY
                )

            return out.getvalue()

    async def quit(self, watch=None):
        """
        Nothing to close: the API keeps its own browser.

        :param object watch: The watch
        """
        return None

    def get_error(self):
        """
        The last error.

        :return: It, or None
        """
        return self.error

    def get_last_status_code(self):
        """
        The page's status.

        :return: It, or None
        """
        return self.status_code

    def screenshot_step(self, step_n):
        """
        Browser steps' screenshots: none (no browser steps).

        :param int step_n: The step

        :return: None
        """
        return None

    def is_ready(self):
        """
        Whether it can fetch.

        :return: True once a Stealth Browser is set up
        """
        return bool(self.api_url)
