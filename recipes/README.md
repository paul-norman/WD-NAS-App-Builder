# Docker recipes

Some self-hosted apps are best run in Docker, through the project's [Docker app](../apps/docker/README.md), rather than as native apps - usually because they're several services together, or move too fast to repackage. Each recipe here is a compose file tested on a WD My Cloud NAS, with what's needed to run it well there, and a README.

| Recipe                     | What it is                                             | Needs                                         |
|----------------------------|--------------------------------------------------------|-----------------------------------------------|
| [Immich](immich/README.md) | Photos and videos: phone backup, albums, faces, search | ~6GB for Docker (a RAM upgrade on 4GB models) |
| [Pi-hole](pihole/README.md) | Ad and tracker blocking for the whole network (DNS)    | Ports 53 and 8053 free; ~25MB                 |
| [Arr stack](arr/README.md) | Request, download and file films and TV (and music, books) into Jellyfin or Plex - connected for you | ~750MB, a share for the data |
| [Frigate](frigate/README.md) | Security cameras: recording, and spotting people, cars and animals - detection on the NAS, a Coral USB or another machine (e.g. a Pi 5 + Hailo-8L) | ~2GB for Docker, ~9GB image, a share for recordings |
| [Linkwarden](linkwarden/README.md) | Bookmarks kept for good: each saved page archived as a screenshot, a PDF and a readable copy | ~1.5GB for Docker, the Nginx app |
| [Hoppscotch](hoppscotch/README.md) | Trying out and testing APIs in the browser, with a team: an alternative to Postman | ~1GB for Docker, the Nginx app, a mail server |
| [Stealth Browser](stealth-browser/README.md) | Google Chrome behind a small web API, stealthed by Patchright: pages built by JavaScript as Markdown, text, HTML or screenshots, past most bot protection, cookie banners rejected - for programs and AI agents (MCP), changedetection.io's watches and μTube's PO tokens | ~2GB for Docker |

The recipes use `docker compose` *(included in the Docker app)*. Their containers also show up in Portainer.

Each recipe follows the [recipe format](../store/SPEC.md#4-recipes): a `recipe.json` describing what it needs and the options its install wizard asks for, so that the [Store app](../apps/store/README.md) can install it without SSH. Each also has a `setup.sh` and a README for installing it by hand.
