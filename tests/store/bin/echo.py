"""
A web server for the tests of a program that sends requests: answers with what it was sent, as JSON (packed with gzip at
/gzip), or sends it elsewhere (/redirect?to=<address>).

    echo.py <port>
"""

import gzip
import http.server
import json
import sys
import urllib.parse


class Echo(http.server.BaseHTTPRequestHandler):
    """One request."""

    def answer(self):
        """Answers any request."""
        url = urllib.parse.urlsplit(self.path)
        sent = self.rfile.read(int(self.headers.get("Content-Length") or 0))

        if url.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", urllib.parse.parse_qs(url.query)["to"][0])
            self.end_headers()

            return

        body = json.dumps({
            "method": self.command,
            "path": self.path,
            "headers": {name.lower(): value for name, value in self.headers.items()},
            "body": sent.decode("utf-8", "replace"),
        }).encode()
        self.send_response(201)
        self.send_header("Content-Type", "application/json")

        if url.path == "/gzip":
            body = gzip.compress(body)
            self.send_header("Content-Encoding", "gzip")

        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = answer


http.server.ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1])), Echo).serve_forever()
