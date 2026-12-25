"""
Runs the TubeHaus server with its web app, in one process.

TubeHaus's server (the package server/tubehaus) answers its API, YouTube's
answers and the video streams; upstream puts Caddy in front of it for the web
app (deploy/Caddyfile.docker). This does that front's work inside the
server's own request handler, so nothing else runs and nothing is passed on
twice:

 - /y/* (the web app's files), the app's pages (/, /watch, /results...: the
   web app's index.html, for browsers) and /login, /signup (auth.html) -
   for an older TV's browser, the copies written for it (web/old/)
 - who may come in: everything but the sign-in pages, the web app's files
   and the health check asks the server first (as Caddy's forward_auth asks
   /api/p/auth/check) - a browser is sent to /login, anything else gets 401.
   Chat apps reading a shared link's title and picture get those alone
 - robots.txt (no search engines) and Caddy's privacy headers

The Nginx app (on the NAS itself) is trusted for X-Forwarded-*; anyone else
connecting directly (on the local network) is plain HTTP.

Run by the app's control script:
    python3 front.py <tubehaus folder> [--doctor]
the folder holding server/tubehaus/ and web/. Its settings come from
the environment (HT_*), as the server's do. --doctor runs the server's own
checks (YouTube reachable, yt-dlp...) and exits.
"""
import email.utils
import mimetypes
import os
import re
import sys
import urllib.parse

ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
WEB = os.path.realpath(os.path.join(ROOT, "web"))

# The app's pages: the web app's index.html for a browser's GET / HEAD
PAGES = re.compile(
    r"/(|watch|results|shorts(/.*)?|channel/.*|c/.*|user/.*|@.*|playlist"
    r"|feed/.*|settings|hashtag/.*)"
)
# ...but not these, which are the server's (feeds, private playlists)
NOT_PAGES = re.compile(r"/feed/(channel/|playlist/|private|webhook/)")
# Open to everyone: the sign-in pages and their API (only its own addresses:
# the server's odd_path refuses the others), the web app's files, the health
# check
OPEN = re.compile(
    r"/(signup|login|robots\.txt|api/p/health)/?\Z|/(y|api/p/auth)/"
)
# A link shared in a chat: the chat app reads its title and picture from a
# small page of the server's, without a sign-in (HT_LINK_PREVIEWS)
SHARED = re.compile(r"/watch\Z|/shorts/")
CHAT_APPS = re.compile(
    r"Discordbot|TelegramBot|Twitterbot|facebookexternalhit|WhatsApp|Slackbot"
    r"|LinkedInBot|SkypeUriPreview|redditbot|Mastodon|Pleroma|Misskey|Synapse"
    r"|Iframely|kakaotalk-scrap",
    re.IGNORECASE,
)
# Older TVs' browsers (Chromium before 85) can't run the web app's scripts
OLD_BROWSER = re.compile(r"Chrome/([1-7]?[0-9]|8[0-4])\.")
# Files that never change under their address (the engine's has its version)
KEPT = re.compile(r"/y/font/[^?]*\.woff2(\?|\Z)|/y/lib/[^?]*\?(.*&)?v=")
KEPT_FOR = "private, max-age=2592000"
HEADERS = {
    "Referrer-Policy": "same-origin",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "SAMEORIGIN",
    "Permissions-Policy": "interest-cohort=(), browsing-topics=()",
}
TYPES = {
    ".webmanifest": "application/manifest+json",
    ".mjs": "text/javascript",
    ".js": "text/javascript",
    ".woff2": "font/woff2",
    ".svg": "image/svg+xml",
    ".json": "application/json",
}


def make_front(handler, base, odd_path):
    """
    The server's request handler, with the front's work done first.

    :param type     handler:  The server's handler class
    :param module   base:     Its settings (read at each request: its
                              settings page changes them)
    :param callable odd_path: Whether an address is one to refuse: one
                              hiding another part of the API

    :return: The handler class
    """

    class Front(handler):
        """The server's handler, serving the web app and its sign-in."""

        def parse_request(self):
            """
            Reads the request; X-Forwarded-* only from the Nginx app.

            :return: Whether the request can be answered
            """
            ok = super().parse_request()

            if ok and self.client_address[0] not in ("127.0.0.1", "::1"):
                for name in ("X-Forwarded-For", "X-Forwarded-Host",
                             "X-Forwarded-Proto"):
                    del self.headers[name]

                self.headers["X-Forwarded-Proto"] = "http"

            return ok

        def send_header(self, keyword, value):
            """
            Sends a header, remembering it (the privacy headers are added
            only where missing); never the Server header.

            :param str keyword: Its name
            :param str value:   Its value
            """
            if keyword.lower() == "server":
                return

            self.__dict__.setdefault("_sent", set()).add(keyword.lower())
            super().send_header(keyword, value)

        def end_headers(self):
            """Adds the privacy headers the reply doesn't have yet."""
            sent = self.__dict__.get("_sent", set())

            for name, value in HEADERS.items():
                if name.lower() not in sent:
                    super().send_header(name, value)

            super().end_headers()
            self.__dict__.pop("_sent", None)

        def do_GET(self):
            """A GET: the front's, or the server's."""
            if not self.front():
                super().do_GET()

        def do_HEAD(self):
            """A HEAD: the front's, or the server's."""
            if not self.front():
                super().do_HEAD()

        def do_POST(self):
            """A POST: refused without a sign-in, or the server's."""
            if not self.front():
                super().do_POST()

        def do_OPTIONS(self):
            """An OPTIONS: refused without a sign-in, or the server's."""
            if not self.front():
                super().do_OPTIONS()

        def front(self):
            """
            Answers what the front answers (as upstream's Caddyfile).

            :return: Whether it was answered
            """
            # (as the server splits it: what is let in is what it answers)
            path, _, query = self.path.partition("?")
            reading = self.command in ("GET", "HEAD")

            if not path.startswith("/") or odd_path(path.rstrip("/")):
                self.reply(404, "text/plain", b"Not found\n")

                return True

            if path == "/robots.txt":
                self.reply(200, "text/plain", b"User-agent: *\nDisallow: /\n")

                return True

            if reading and SHARED.match(path) and self.from_chat_app():
                return False

            if not OPEN.match(path) and not self.allowed():
                self.refuse()

                return True

            if path in ("/login", "/signup") and reading:
                self.send_static("y/auth.html")

                return True

            if path.startswith("/y/"):
                if reading:
                    self.send_static(urllib.parse.unquote(path[1:]))
                else:
                    self.reply(405, "text/plain", b"")

                return True

            query = urllib.parse.parse_qs(query, keep_blank_values=True)

            if (
                reading
                and PAGES.fullmatch(path)
                and not NOT_PAGES.match(path)
                and "text/html" in (self.headers.get("Accept") or "")
                and "classic" not in query
            ):
                self.send_static("index.html")

                return True

            return False

        def from_chat_app(self):
            """
            Whether a chat app asks, for the preview of a shared link.

            :return: Whether its User-Agent is one's
            """
            agent = self.headers.get("User-Agent") or ""

            return bool(CHAT_APPS.search(agent))

        def allowed(self):
            """
            Whether the server lets this request in: as its
            /api/p/auth/check answers (no accounts, guests welcome, or
            signed in).

            :return: Whether it may come in
            """
            self.__dict__.pop("_basic", None)
            self.__dict__.pop("_held_off", None)

            return bool(
                not base.ACCOUNTS or base.GUESTS or self.cookie_user()
            )

        def refuse(self):
            """
            Sends a browser to the sign-in page, anything else a 401 (or a
            429 after too many wrong passwords).
            """
            self.drop_body()

            if "text/html" in (self.headers.get("Accept") or ""):
                back = urllib.parse.quote(self.path, safe="")
                self.send_response(302)
                self.send_header("Location", f"/login?r={back}")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", "0")
                self.end_headers()

                return

            self.ask_sign_in()

        def drop_body(self):
            """
            Closes the connection after the reply when the request may have
            a body: unread, it would be taken for the next request.
            """
            if self.command not in ("GET", "HEAD"):
                self.close_connection = True

        def reply(self, code, kind, body):
            """
            Sends a small reply.

            :param int   code: Its status
            :param str   kind: Its Content-Type
            :param bytes body: Its body
            """
            self.drop_body()
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()

            if self.command != "HEAD":
                self.wfile.write(body)

        def send_static(self, name):
            """
            Sends one of the web app's files, or a 404: an older TV's
            browser its own copy, where there is one. Checked with its ETag /
            Last-Modified every time (no-cache), but for the fonts and the
            playback engine.

            :param str name: Its path in web/
            """
            file = os.path.realpath(os.path.join(WEB, name))

            if OLD_BROWSER.search(self.headers.get("User-Agent") or ""):
                old = os.path.realpath(os.path.join(WEB, "old", name))
                file = old if os.path.isfile(old) else file

            if not file.startswith(WEB + os.sep) or not os.path.isfile(file):
                self.reply(404, "text/plain", b"Not found\n")

                return

            stat = os.stat(file)
            cache = KEPT_FOR if KEPT.match(self.path) else "no-cache"
            tag = '"%x-%x"' % (int(stat.st_mtime), stat.st_size)
            modified = email.utils.formatdate(stat.st_mtime, usegmt=True)
            kind = TYPES.get(os.path.splitext(file)[1].lower())
            kind = kind or mimetypes.guess_type(file)[0]
            kind = kind or "application/octet-stream"

            if kind.startswith("text/") or kind.endswith(("json", "+xml")):
                kind += "; charset=utf-8"

            if self.headers.get("If-None-Match") == tag:
                self.send_response(304)
                self.send_header("ETag", tag)
                self.send_header("Cache-Control", cache)
                self.end_headers()

                return

            with open(file, "rb") as handle:
                body = handle.read()

            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Cache-Control", cache)
            self.send_header("ETag", tag)
            self.send_header("Last-Modified", modified)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()

            if self.command != "HEAD":
                self.wfile.write(body)

    return Front


def run():
    """
    Starts the server, with the front's handler in place of its own.

    :raises RuntimeError: When the server no longer takes its handler from
                          where it's replaced
    """
    sys.path.insert(0, os.path.join(ROOT, "server"))
    from tubehaus import app
    from tubehaus.core import base, limits

    # (without this check, a changed server would run without the front:
    # no web app, and nobody asked to sign in)
    if "H" not in app.main.__code__.co_names:
        raise RuntimeError("the server's main() doesn't use app.H")

    app.H = make_front(app.H, base, limits.odd_path)
    app.main()


if __name__ == "__main__":
    run()
