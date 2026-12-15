# Stealth Browser - Docker recipe

[Stealth Browser API](https://github.com/paul-norman/stealth-browser-api) on the NAS: Google Chrome, stealthed by [Patchright](https://github.com/Kaliiiiiiiiii-Vinyzu/patchright), behind a small HTTP API and an MCP server. Give it a URL and get the JavaScript-rendered page back as Markdown, text, HTML or a screenshot, or a report of why it failed to load. It gets past most bot protection, rejects cookie banners and reads PDFs; it can send POSTs with a body and headers from inside Chrome, and keep a tab open as a session for logins and forms. It runs in Docker, through the project's [Docker app](../../apps/docker/README.md), from the project's published image *(pinned by version and digest)*.

Two apps use it by themselves when they're installed too:

- The [changedetection.io app](../../apps/changedetection/README.md): a watch set to **Stealth Browser** *(its Request tab)* loads its page here.
- The [μTube app](../../apps/utube/README.md): YouTube's **PO tokens** for SABR *(YouTube's own streaming, μTube's fallback)* are made here, in a real Chrome tab running YouTube's BotGuard *(its `/youtube/minters` API)* - YouTube rejects those made without a real browser.

## How it works

- Chrome runs **with a window**, on a virtual display *(Xvfb)*, driven by Patchright inside the container - nothing outside it drives Chrome directly *(there is no DevTools port)*: programs ask the API for pages.
- **Its API is on port 3917** *(the wizard's "Port")*, on the NAS itself only *(127.0.0.1)*, or on the network too if you choose so *("Reachable from")* - host networking, so the address it listens on is the NAS's own.
- **Every request needs its token** *(`API_TOKEN`, generated at install)*: `Authorization: Bearer <token>`, or `?token=<token>`. Whoever has it can have the browser load any page the NAS can reach - including others on your network.
- **Its Chrome profile is kept** *(a Docker volume, `stealth-browser_profile`)*: cookies, such as a cleared bot challenge's, survive restarts and updates. Chrome itself restarts once a day *(it leaks memory)*.
- **Its admin page** *(`/admin/`)*: what it's doing - pages open and waiting, sessions, its browsers, the cache, memory, YouTube's minters and attestations, the recent log - and buttons to restart a browser, close the sessions, clear the cache or test and reset YouTube's minter. You sign in with its token; your browser stays signed in for 30 days.
- Up to 4 pages load at once *(the wizard's "Pages at once")*; others wait their turn. It's capped at 2GB of memory.

## Its admin page

The Store's **Open** button *(Recipes → Stealth Browser)* opens it - sign in with the token: its **API token**, on the same page in the Store *(**Show**)*, or over SSH: `grep API_TOKEN /mnt/HD/HD_a2/Nas_Prog/_stealth-browser/.env`:

- **With the [Nginx app](../../apps/nginx/README.md)**: at `https://browser.<your domain>/admin/`, over HTTPS. Nginx passes on only `/admin/` - the API itself stays where "Reachable from" puts it.
- **Without it**: at `http://<NAS address>:3917/admin/`, only when "Reachable from" is the network too. On the NAS itself only, there's no Open button: install the Nginx app *(its site is added by itself)*, or choose the network too.

## Using it

From the NAS, with its token *(its **API token** on its page in the Store, or over SSH: `grep API_TOKEN /mnt/HD/HD_a2/Nas_Prog/_stealth-browser/.env`)*:

```sh
TOKEN=...
curl -s -H "Authorization: Bearer ${TOKEN}" 'http://127.0.0.1:3917/?markdown=https://example.com/'
curl -s -H "Authorization: Bearer ${TOKEN}" 'http://127.0.0.1:3917/?screenshot=https://example.com/' -o page.png
curl -s -H "Authorization: Bearer ${TOKEN}" http://127.0.0.1:3917/ -d '{"url": "https://example.com/", "format": "source"}'
```

Everything it can do - the options, POSTs and headers, sessions, diagnostics - is in [its README](https://github.com/paul-norman/stealth-browser-api#http-api).

**An AI agent on a computer** *("Reachable from": the network too)*: Claude Code, for example:

```sh
claude mcp add --scope user --transport http stealth-browser http://<NAS address>:3917/mcp --header "Authorization: Bearer <token>"
```

## Before you start

- The [Docker app](../../apps/docker/README.md) installed.
- About 2GB of memory for Docker while it runs, and 4GB of disk *(the image is about 2GB)*. Docker's `overlay2` storage driver is recommended: the image is large.

## Files

- `compose.yaml` - the container; `example.env` - its settings, for `setup.sh`
- `recipe.json`, `description.md`, `icon.svg`, `hooks/post_install.sh` *(waits for the API to answer, then has the changedetection.io and μTube apps use it, if they're installed)*, `hooks/pre_uninstall.sh` *(the apps stop using it)* - the [recipe format](../../store/SPEC.md#4-recipes), for the [Store app](../../apps/store/README.md)
- `setup.sh` - installs it by hand, over SSH (below)

## Setting it up

**With the [Store app](../../apps/store/README.md)**: **Recipes → Stealth Browser → Install**. Once it answers, the changedetection.io and μTube apps *(if installed)* use it *(they restart)* - their pages show "The Stealth Browser on this NAS". Installing changedetection.io later: choose "The Stealth Browser on this NAS" on its page; μTube uses it by itself.

**By hand**, over SSH: copy this folder to the NAS *(e.g. to `Public/stealth-browser` over SMB)*, then run:

```sh
sh /mnt/HD/HD_a2/Public/stealth-browser/setup.sh
```

## Good to know

- **Its log**: on its admin page, or `docker logs stealth-browser`; its state *(pages open, the queue, the browsers)*: `curl -s http://127.0.0.1:3917/health` *(no token needed)*.
- **Removing it**: the Store's uninstall first has the apps stop using it *(changedetection.io's watches go back to plain requests; μTube goes back to its built-in PO token minter)*. By hand: choose "None" on changedetection.io's page and "μTube's built-in minter" on μTube's, then `docker compose down` in `/mnt/HD/HD_a2/Nas_Prog/_stealth-browser`. The profile volume stays; `docker volume rm stealth-browser_profile` removes it.
- **Updating**: a newer image means a new version of the recipe *(the Store updates it)*; by hand, change the image in `compose.yaml` and run `docker compose pull && docker compose up -d` in its folder.
