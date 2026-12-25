# TubeHaus App

[TubeHaus](https://github.com/biolend83/tubehaus) is a private YouTube client for the household: search, subscriptions, playlists, history, Shorts and music, with no Google account and no tracking. It's a web app *(in any browser, installable as an app on phones)*, and TubeHaus's own apps *(Android, Android TV, Windows, macOS, Linux, iPhone and iPad)* sign in to it too. It runs natively on the NAS *(no Docker)*, with its own Python. It's not affiliated with YouTube or Google.

- Its address is `https://tubehaus.<domain>`, through the [Nginx app](../nginx/README.md) *(added automatically)*. With the Nginx app installed, TubeHaus is **only reachable through it** by default *(it listens on the NAS itself only, `127.0.0.1:3011`)*. Without the Nginx app *(or with that setting off, on the page)* it's also at `http://<nas-ip>:3011` on the local network, over plain HTTP.
- **Its first start**: open it and type its **setup code**, shown on the management page *(Apps → TubeHaus)* until it's set up. It then asks how it'll be used - alone, a family *(an account each, with their own subscriptions and history)*, anyone, or no sign-in - and makes the first account. Everything else is on its own settings page *(Settings → Server settings)*: accounts and guests, its name, quality and load limits, single sign-on.
- **YouTube is asked from the NAS's own address**, directly. Upstream's Docker setup sends it through Cloudflare WARP, a way round YouTube refusing cloud servers' addresses: a home connection doesn't need it, so it's left out. As one home address can be **rate-limited by YouTube** *("This content isn't available, try again later", for up to an hour)*, TubeHaus doesn't pre-load the videos it expects you to open next *(upstream's 4 recommended after each video and each search's first 4)*, and it pauses its background lookups when YouTube says so. The page's **Check YouTube access** runs TubeHaus's own checks *(YouTube reachable, Deno, yt-dlp, ffmpeg)*.
- What plays its videos: its **SABR helper** *(YouTube's web player's streams, with their "proof of origin" tokens, run by Deno - on the NAS itself only, port 3033)* and its built-in engine, with yt-dlp for live streams. Videos saved for watching offline are joined by its own small ffmpeg *(streams copied as they are)* and kept in `_tubehaus/state/dl` *(the limit is on its settings page)*.
- Left out *(all optional upstream)*: WARP, bgutil-pot *(PO tokens for yt-dlp's live streams: its release needs a newer glibc than the NAS's - some live streams may not play)* and whisper.cpp *(live captions: too slow without AVX)*.
- It runs as its own user *(`tubehaus`, ID 499)*, with its helpers *(stopped with it)*. Its data is kept in `Nas_Prog/_tubehaus`, across reinstalls and removal: `state/` is TubeHaus's own *(accounts, libraries, settings in `config.json`, saved videos)*; `settings` *(where it listens)* is the app's.
- It's TubeHaus's release *(GitHub's archive of its tag, pinned by SHA256)*: its server *(Python, standard library only)* and web app, in a portable build of Python 3.14 *(python-build-standalone, trimmed: no IDLE, Tk, tests or pip)*, with Deno, yt-dlp and yt-dlp's EJS solver from PyPI *(each pinned by its SHA256)*.
- **The front** *([`front.py`](front.py))*: upstream serves the web app with Caddy in front of the server *(`deploy/Caddyfile.docker`)*. The app does that front's work in the server's own process instead - the web app's files and pages, its sign-in pages, asking the server who may come in *(a browser without a sign-in is sent to `/login`, anything else refused; chat apps get a shared link's title and picture only)*, older TVs' own copies of the web app, robots.txt and the privacy headers - so nothing else runs and the video streams aren't passed on twice. `X-Forwarded-*` headers are only trusted from the Nginx app *(on the NAS itself)*.
- For the Intel models only: Deno has no 32-bit ARM build.
- Upstream's releases come quickly: the weekly check shows a NAS alert when there's a new one *(its server's, `v<version>` - not its apps', `app-v<version>`)*.

## Building the TubeHaus app

From the project root directory:

```bash
./build.sh tubehaus
```

This first runs `static/tubehaus` *(once per version)*. The WD bin files will be created in `packages/tubehaus/`.

If you don't have docker installed, see the [guide](../../docker/README.md) in the `docker` directory. If you're on Windows 10 or 11, see the [Windows guide](../../docker/WINDOWS.md) for WSL / docker installation.
