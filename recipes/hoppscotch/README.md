# Hoppscotch

[Hoppscotch](https://hoppscotch.io/) is a web app for trying out and testing APIs, an alternative to Postman: REST, GraphQL, WebSocket, Socket.IO and MQTT requests, environments, scripts, tests and history - in the browser, with workspaces shared by a team *(each member an owner, editor or viewer)*. This is its free Community Edition, MIT.

It's a Docker recipe *(through the [Docker app](../../apps/docker/README.md); Intel models)*, in Hoppscotch's own image.

## What it runs

| Container | What it is |
|-----------|------------|
| `hoppscotch` | Hoppscotch (`hoppscotch/hoppscotch`, pinned by version and digest): the app, its admin dashboard and its API |
| `hoppscotch_postgres` | PostgreSQL 17 *(its own, not the PostgreSQL app's)*, which only Hoppscotch can reach |
| `hoppscotch_proxy` | Its request proxy *(below)*, from the same image |
| `hoppscotch_front` | A web server putting those on one address, published on the NAS itself only: `127.0.0.1:3004` |

Allow it **1GB of memory for Docker** *(the Docker app's memory share)* and about 3GB of disk for the images. Everything is kept in `Nas_Prog/_hoppscotch`: `pgdata/` *(its database: accounts, workspaces, requests)* and `.env` *(root's only)*. Keep `.env` with any backup of the database: `DATA_ENCRYPTION_KEY` is what its secrets are encrypted with.

## Installing

With the [Store app](../../apps/store/README.md): its wizard asks for your email address and a mail server. The [Nginx app](../../apps/nginx/README.md) is required, with a domain: Hoppscotch is reached at `https://hoppscotch.<domain>`, and its admin dashboard at `/admin`.

**It needs a mail server.** Hoppscotch has no passwords: it emails a link to sign in *(opened in the same browser)*. Use your email provider's SMTP server, often with an app password. The install checks that it answers, and says so if it doesn't: correct it in the recipe's settings in the Store.

To try it without one, the [Mailpit app](../../apps/mailpit/README.md) can catch the emails *(mail server: the NAS's address, port 1026, no encryption)* - but then anybody who can open Mailpit can sign in as anybody.

By hand, without the Store: copy this folder to the NAS and run `sh setup.sh`, fill in the file it names, and run it again.

## Who can use it

- **You're the admin**, with the email address given to the wizard: the install makes that account itself *(Hoppscotch would make whoever signs in first the admin)*.
- **Everybody else needs an invitation**: in the admin dashboard *(Users → Invited users)*, or to a workspace. Hoppscotch's Community Edition makes an account for anyone who types in an email address, so the recipe adds a rule to its database that refuses those who weren't invited - however they sign in. They only see an error.
- Signing in with Google, GitHub or Microsoft can be added in the admin dashboard *(Settings)*. Invitations are needed there too.
- Removing somebody in the admin dashboard removes their invitation as well.

## Sending requests

A browser refuses many requests to other sites *(CORS)*, so each person chooses once how theirs are sent, in Hoppscotch's **Settings → Interceptor**:

| Interceptor | When |
|---|---|
| **Proxy** | The easiest: the NAS sends the requests, with nothing to install. Its address is filled in already |
| **Browser** *(the default)* | Only reaches APIs that allow it |
| **Agent**, or the **browser extension** | Sent from your own computer - for APIs on its `localhost`, which the NAS can't reach |

**The proxy** is this recipe's own *([`hooks/proxy.mjs`](hooks/proxy.mjs))*. Hoppscotch's uses a public server of theirs, or [Proxyscotch](https://github.com/hoppscotch/proxyscotch), which works for anyone who can reach it. This one only works for people signed in, and reaches the internet and your network, but never its own containers.

It also refuses **the NAS itself**, whose services may trust what comes from there. To test an API that runs on the NAS, switch on "Requests to the NAS itself" in the recipe's settings: everyone with an account can then reach the NAS's services through it. The NAS's addresses are noted when the recipe is installed, updated or its settings saved, so save them again if its address changes.

Requests can take up to 60 seconds, and answers can be up to 50MB. Its own errors are shown as the answer, as `proxy_error`.

## Changes from Hoppscotch's own compose file

- Everything on one address *(Hoppscotch's subpath mode)*, on `127.0.0.1` only, through the Nginx app.
- Its database is updated when it starts, rather than by a container of its own.
- The front and proxy containers, the admin's account and the rule for accounts, as above.
- Its health checked every 30 seconds, not every 2; container logs capped.

Hoppscotch's anonymous statistics are off *(they can be switched on in the admin dashboard)*. Its dashboard's welcome page, which has them and a newsletter already switched on, is skipped.

## Its address and emails

Its address is the Nginx app's site for it, written to `site.env` by its hooks. If the Nginx app's domain changes, save the recipe's settings in the Store again to bring it up to date.

The email settings can also be changed in Hoppscotch's admin dashboard. An update keeps those; saving the recipe's settings in the Store replaces them with the Store's.

## Updating

The Store updates the recipe with new Hoppscotch releases. By hand: change the image in `compose.yaml` *(three times)*, then `docker compose pull && docker compose up -d` in `Nas_Prog/_hoppscotch`.
