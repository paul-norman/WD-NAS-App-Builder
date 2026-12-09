"""
A stand-in for the Stealth Browser recipe's YouTube PO token minters, for the
app's tests: it answers /health (no token), and GET /youtube/minters (with its
token) as the API does - one minter open. A request without the token gets a
401. Each request is appended to a log, as JSON lines.

    python3 potoken_api.py <port> <token> <log file>
"""
import http.server
import json
import sys

PORT = int(sys.argv[1])
TOKEN = sys.argv[2]
LOG = sys.argv[3]


class Handler(http.server.BaseHTTPRequestHandler):
    """
    Answers the API's requests.
    """

    def log_message(self, format, *args):
        """
        Keeps the default access log quiet.

        :param str   format: The message's format
        :param tuple args:   Its values
        """

    def send(self, code, data):
        """
        Sends a JSON answer.

        :param int  code: The status code
        :param dict data: What to send (made JSON)
        """
        body = json.dumps(data).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        """
        Answers /health, and the list of minters (with the token).
        """
        auth = self.headers.get("Authorization", "")

        with open(LOG, "a") as log:
            log.write(json.dumps({"path": self.path, "auth": auth}) + "\n")

        if self.path == "/health":
            self.send(200, {"ok": True})

            return

        if auth != f"Bearer {TOKEN}":
            self.send(401, {"error": "Unauthorised"})

            return

        if self.path == "/youtube/minters":
            minter = {
                "id": "standin",
                "integrityTokenLength": 4321,
                "expiresInSecs": 40000,
            }
            self.send(200, {"minters": [minter]})

            return

        self.send(404, {"error": "Not found"})


http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
