# μTube App

[μTube](https://github.com/paul-norman/uTube) is a private, multi-user YouTube front end for the household: the browser only ever talks to μTube, never to Google. It plays videos and live streams *(sound only too)* with captions, chapters, SponsorBlock, DeArrow and Return YouTube Dislike; it has search with YouTube's filters, channels, playlists and comments, accounts with subscriptions, playlists and opt-in history, child accounts *(YouTube Kids or Restricted Mode)*, and settings that hide whatever you don't want to see *(Shorts, comments, view counts...)*. It's a web app that mirrors YouTube's layout and addresses, installable as an app over HTTPS. It runs natively on the NAS *(no Docker)*: one program. It's not affiliated with YouTube or Google.

- Its address is `https://utube.<domain>`, through the [Nginx app](../nginx/README.md) *(added automatically)*. With the Nginx app installed, μTube is **only reachable through it** by default *(it listens on the NAS itself only, `127.0.0.1:8105`)*. Without the Nginx app *(or with that setting off, on the page)* it's also at `http://<nas-ip>:8105` on the local network, over plain HTTP. Its own default port, 8095, is the Music Assistant app's.
- **Its first start**: the management page *(Apps → μTube)* shows its **setup code** until there's an admin: open μTube and create the first admin account with it. Until then, and afterwards by default, guests on the local network can watch. Everything else - accounts, guests, the settings everyone gets and those locked - is in μTube's own Administration.
- **How it plays**: YouTube's direct links first *(they need nothing else)*, then SABR - YouTube's own web streaming - when they fail. SABR needs a **PO token** for each video, made by YouTube's BotGuard; since about December 2026 YouTube only accepts tokens made in a real browser. The page's **PO tokens from**:
  - **The Stealth Browser on this NAS** *(the [Stealth Browser recipe](../../recipes/stealth-browser/README.md), in the Store)*: its port and token are read from the recipe's settings at each start, so there's nothing to fill in. Installing the recipe switches μTube to it *(restarted)*, and so does installing μTube with the recipe already there; removing the recipe switches μTube back to its built-in minter.
  - **A browser service on another machine** *(e.g. stealth-browser-api in Docker on a PC)*: its address and its API token *(kept in the app's settings, root's only; left empty when saving keeps the saved one)*. It must be on the same internet connection as the NAS: YouTube expects tokens from the address that streams.
  - **μTube's built-in minter** *(jsdom)*: YouTube now rejects its tokens, so SABR fails - only the direct links play.
- **Play first**: direct links then SABR *(the default)*, or the other way round, if YouTube breaks the direct links.
- **Check YouTube access** on the page runs μTube's own `--doctor`: its data folder, database, workers, YouTube, and the PO token service *(with its token; it opens no minter)*.
- It runs as its own user *(`utube`, ID 498)*. Its data is kept in `Nas_Prog/_utube`, across reinstalls and removal: `data/` is μTube's own *(its database, `utube.db`, and the copies it makes before a new version changes it, in `data/backups`)*; `settings` *(where it listens, its PO tokens and source order)* is the app's; `utube.log` its log *(kept under 1MB)*. μTube logs no videos or searches at its default level.
- `X-Forwarded-*` headers are only trusted from the NAS itself *(the Nginx app)*, so μTube sees each device's own address - guests are limited to the local network by it.
- It's μTube's official release for Linux x64 *(one program, compiled with Bun - pinned by the SHA256 its release publishes)*, checked by running its own `--doctor` when built. It runs on processors without AVX, such as the PR2100's and PR4100's.
- For the Intel models only: μTube has no 32-bit ARM build.
- The weekly check shows a NAS alert when there's a new release.

## Building the μTube app

From the project root directory:

```bash
./build.sh utube
```

This first runs `static/utube` *(once per version)*. The WD bin files will be created in `packages/utube/`.

If you don't have docker installed, see the [guide](../../docker/README.md) in the `docker` directory. If you're on Windows 10 or 11, see the [Windows guide](../../docker/WINDOWS.md) for WSL / docker installation.
