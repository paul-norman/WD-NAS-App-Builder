"""
A stand-in for the Stealth Browser recipe's API, for the app's tests: it
answers /health (no token), and POST / (with its token) as the API does - a
page's HTML (format source: a page naming the URL and the request, with
X-Upstream-Status) or a PNG (format screenshot). Each request is appended to
a log, as JSON lines.

    python3 stealth_api.py <port> <token> <log file>
"""
import http.server
import json
import struct
import sys
import zlib


def png(width=64, height=48):
    """
    A small grey PNG, standard library only.

    :param int width:  Its width
    :param int height: Its height

    :return: Its bytes
    """

    def chunk(kind, data):
        """
        One PNG chunk.

        :param bytes kind: Its type
        :param bytes data: Its data

        :return: Its bytes
        """
        crc = zlib.crc32(kind + data) & 0xFFFFFFFF

        return struct.pack(">I", len(data)) + kind + data + struct.pack(
            ">I", crc
        )

    pixels = b"".join(b"\x00" + b"\x80" * width * 3 for _ in range(height))
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)

    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(pixels))
        + chunk(b"IEND", b"")
    )


class Handler(http.server.BaseHTTPRequestHandler):
    """The API's answers."""

    def answer(self, status, content_type, body, headers=None):
        """
        Sends an answer.

        :param int   status:       Its status
        :param str   content_type: Its content type
        :param bytes body:         Its body
        :param dict  headers:      Other headers
        """
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))

        for name, value in (headers or {}).items():
            self.send_header(name, value)

        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        """/health, as the API answers it."""
        if self.path == "/health":
            self.answer(200, "application/json", b'{"ok": true}')

            return

        self.answer(404, "text/plain", b"Not found\n")

    def do_POST(self):
        """POST /: a page's HTML or a screenshot, with the token."""
        length = int(self.headers.get("Content-Length") or 0)
        request = json.loads(self.rfile.read(length) or b"{}")

        with open(sys.argv[3], "a", encoding="utf-8") as log:
            log.write(json.dumps(request) + "\n")

        if self.headers.get("Authorization") != f"Bearer {sys.argv[2]}":
            self.answer(401, "text/plain", b"Unauthorised\n")

            return

        if request.get("format") == "screenshot":
            self.answer(200, "image/png", png())

            return

        page = (
            "<html><head><title>Stealth</title></head><body>"
            f"<p>Loaded by the stealth stand-in: {request.get('url')}</p>"
            "</body></html>"
        )
        headers = {
            "X-Upstream-Status": "200",
            "X-Final-Url": request.get("url", ""),
            "X-Blocked": "no",
        }
        self.answer(
            200, "text/html; charset=utf-8", page.encode("utf-8"), headers
        )

    def log_message(self, *args):
        """Quiet: the requests are logged as JSON instead."""


http.server.ThreadingHTTPServer(
    ("127.0.0.1", int(sys.argv[1])), Handler
).serve_forever()
