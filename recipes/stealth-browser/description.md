Google Chrome on your NAS behind a small web API: give it a page's address and get the page back once its JavaScript
has run - as Markdown, text, HTML or a screenshot - or a report of why it failed to load.

- **Stealthed**: Chrome runs with a window (on a virtual display), driven by Patchright, so it gets past most bot
  protection. Its profile is kept, so a challenge it has cleared stays cleared.
- **Tidy pages**: cookie banners rejected, the main content as Markdown, PDFs read as text.
- **More than a fetch**: POSTs and other requests with a body and headers, sent from inside Chrome; HTTP logins; and
  sessions - a tab kept open to click, type and scroll, with human-like mouse and keyboard input - for logins and forms.
- **Used by changedetection.io**: with the changedetection.io app installed, it uses this browser by itself - set a
  watch to **Stealth Browser** (its Request tab) to load its page here.
- **Used by μTube**: with the μTube app installed, YouTube's PO tokens for its SABR streams are made here, in a real
  Chrome tab - YouTube rejects those made without one.
- **For AI agents too**: an MCP server, so an agent such as Claude can browse through it.
- **A token on every request**, generated at install. It's on the NAS itself only unless you choose the network too.
- **An admin page**, opened from the Store (over HTTPS with the Nginx app): what it's doing, its recent log, and
  buttons to restart its browsers, clear its cache or reset YouTube's minter. You sign in with its token.

It needs the Docker app, and about 2GB of memory while it runs (it's capped there).
