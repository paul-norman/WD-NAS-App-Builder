"""
A mail server for the tests: takes any email, and keeps each in a file.

    smtp.py <port> <folder>

It wants a login (tester / Mail-pass-123): AUTH PLAIN or LOGIN, without encryption.
"""

import base64
import pathlib
import socketserver
import sys

FOLDER = pathlib.Path(sys.argv[2])


class Session(socketserver.StreamRequestHandler):
    """One connection."""

    def say(self, text):
        """
        Sends a line.

        :param str text: The line
        """
        self.wfile.write(text.encode() + b"\r\n")

    def hear(self):
        """
        Reads a line.

        :return: The line, without its end
        """
        return self.rfile.readline().decode("utf-8", "replace").rstrip("\r\n")

    def handle(self):
        """Talks SMTP until the other side leaves."""
        logged_in = False
        self.say("220 test")

        while line := self.hear():
            command = line.upper()

            if command.startswith("EHLO"):
                self.say("250-test")
                self.say("250 AUTH PLAIN LOGIN")
            elif command.startswith("AUTH PLAIN"):
                given = line.split(" ")[2:] or [self.ask("")]
                logged_in = base64.b64decode(given[0]) == b"\0tester\0Mail-pass-123"
                self.say("235 ok" if logged_in else "535 wrong login")
            elif command.startswith("AUTH LOGIN"):
                user, password = self.ask("VXNlcm5hbWU6"), self.ask("UGFzc3dvcmQ6")
                logged_in = (base64.b64decode(user), base64.b64decode(password)) == (b"tester", b"Mail-pass-123")
                self.say("235 ok" if logged_in else "535 wrong login")
            elif command.startswith("MAIL") and not logged_in:
                self.say("530 log in first")
            elif command == "DATA":
                self.say("354 go on")
                text = []

                while (part := self.hear()) != ".":
                    text.append(part)

                (FOLDER / f"{len(list(FOLDER.iterdir())) + 1:03}.eml").write_text("\n".join(text), encoding="utf-8")
                self.say("250 kept")
            elif command == "QUIT":
                self.say("221 bye")

                return
            else:
                self.say("250 ok")

    def ask(self, prompt):
        """
        Asks for one part of a login.

        :param str prompt: What to ask, in base64

        :return: The answer
        """
        self.say(f"334 {prompt}")

        return self.hear()


FOLDER.mkdir(parents=True, exist_ok=True)
socketserver.ThreadingTCPServer.allow_reuse_address = True
socketserver.ThreadingTCPServer(("0.0.0.0", int(sys.argv[1])), Session).serve_forever()
