Hoppscotch is a web app for trying out and testing APIs - an alternative to Postman that runs on your NAS, in any
browser.

- **Requests**: REST, GraphQL, WebSocket, Socket.IO, MQTT and more, with environments, scripts, tests and history.
- **For a team**: shared workspaces of collections and environments, where each person is an owner, editor or viewer.
- **Imports** from Postman, Insomnia, OpenAPI and cURL (Bruno can export its collections in Postman's format).
- **Its own request proxy** on the NAS, for the requests a browser may not send by itself - only for people signed in.

**It needs a mail server** (SMTP, e.g. your email provider's): Hoppscotch has no passwords, and emails a link to sign in.

You're the admin, with the email address you give here. Nobody else can make an account until you invite them, in the
admin dashboard (`https://hoppscotch.<domain>/admin`).

It runs as four small containers - Hoppscotch, its database (PostgreSQL), its request proxy and the web server in front
of them - in up to **1GB of memory for Docker**. It's reached through the Nginx app, at `https://hoppscotch.<domain>`.
