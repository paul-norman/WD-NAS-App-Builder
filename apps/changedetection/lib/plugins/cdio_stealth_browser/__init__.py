"""
The app's changedetection.io plugin: a fetch method that loads pages
through the Stealth Browser recipe's API (Chrome, stealthed by Patchright,
behind a small HTTP API) instead of driving a browser itself - so pages get
the API's stealth, kept profile, cookie banners rejected and PDFs.

changedetection_ctl.sh puts this folder on PYTHONPATH, where
changedetection.io finds it by its entry point (the dist-info folder next to
it), and sets it up with:

    STEALTH_BROWSER_URL    the API's address, e.g. http://127.0.0.1:3917
    STEALTH_BROWSER_TOKEN  its token

Without STEALTH_BROWSER_URL it adds nothing (no browser set up). With it,
watches set to "Chrome/Javascript" use it too, when there's no DevTools
browser for that.
"""
import os

from changedetectionio.plugin_api import hookimpl

# The fetch method's name, kept in each watch's settings (fetch_backend)
FETCHER_NAME = "html_stealth_browser"
ICON = "cdio_stealth_browser.svg"


def configured():
    """
    Whether a Stealth Browser is set up (the app's browser setting).

    :return: True if its address is in the environment
    """
    return bool(os.getenv("STEALTH_BROWSER_URL", "").strip())


@hookimpl
def register_content_fetcher():
    """
    Adds the fetch method, while a Stealth Browser is set up.

    :return: (its name, its fetcher class), or None
    """
    if not configured():
        return None

    from .fetcher import fetcher

    return (FETCHER_NAME, fetcher)


@hookimpl
def select_fetch_backend(watch, datastore, backend_name, failed_fetch, tried):
    """
    Has watches set to "Chrome/Javascript" use the Stealth Browser when
    there's no DevTools browser for them (none set up: they'd fail).

    :param object watch:        The watch being checked
    :param object datastore:    changedetection.io's datastore
    :param str    backend_name: The fetch method it would use
    :param object failed_fetch: None before fetching, else the error
    :param list   tried:        The fetch methods tried in this check

    :return: This fetch method's name, or None
    """
    no_devtools = not (
        os.getenv("PLAYWRIGHT_DRIVER_URL") or os.getenv("WEBDRIVER_URL")
    )

    if (
        failed_fetch is None
        and configured()
        and no_devtools
        and backend_name == "html_webdriver"
    ):
        return FETCHER_NAME

    return None


@hookimpl
def fetcher_status_icon(fetcher_name):
    """
    The icon next to watches using it, in the watch list.

    :param str fetcher_name: A watch's fetch method

    :return: The icon's details, or None for other fetch methods
    """
    if fetcher_name != FETCHER_NAME:
        return None

    return {
        "filename": ICON,
        "alt": "Stealth Browser",
        "title": "Loaded by the Stealth Browser",
        "group": "plugin",
        "style": "height: 1em;",
    }


@hookimpl
def plugin_static_path():
    """
    Its files served at /static/plugin/<file name> (the icon).

    :return: The folder
    """
    return os.path.join(os.path.dirname(__file__), "static")
