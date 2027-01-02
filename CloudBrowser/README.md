# Messenger Cloud Browser & Two-Way Audio Bridge (iOS 9.3.5)

Run real **Facebook Messenger** WebRTC calls (`https://www.messenger.com`) inside a Docker container with two-way live microphone & speaker streaming over TLS/HTTPS directly into the iPad iOS 9.3.5 app.

## Why Render Free (512 MB) Freezes
Meta has **no** open-source native calling library (unlike WhatsApp's `meowcaller`). Messenger calls require a real Chromium browser with WebRTC (`Rsys`), which needs **1 GB–2 GB RAM** and a **persistent `/data` disk** so your login cookies are never wiped on restart.

## Live Free, No-PC Hosting Options
1. **Oracle Cloud Always Free (`https://www.oracle.com/cloud/free/`) — Best Overall**
   - Up to **4 ARM cores / 24 GB RAM**, always on (never sleeps), permanent disk at `/data`.
   - Requires a credit card for identity verification only ($0 charged).
   - `server.mjs` automatically detects `/data`, raises Chromium's V8 memory cap, and persists your Messenger session in `/data/chrome-profile/saved_cookies.json`.

2. **Leapcell (`https://leapcell.io`) — High RAM Hobby Tier**
   - Up to **4 GB RAM** on the free tier (sleeps when idle). If using ephemeral storage, set your `FB_COOKIES` environment variable to keep login restored automatically.

3. **Northflank (`https://app.northflank.com`) — Developer Sandbox**
   - Always-on free sandbox tier (up to 2 services + 1 DB).
