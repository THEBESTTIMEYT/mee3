# Messenger Cloud Browser & Two-Way Audio Bridge (iOS 9.3.5)

Run real **Facebook Messenger** WebRTC calls (`https://www.messenger.com`) inside a Docker container with two-way live microphone & speaker streaming over TLS/HTTPS directly into the iPad iOS 9.3.5 app.

## Why Render Free (512 MB) Freezes
Meta has **no** open-source native calling library (unlike WhatsApp's `meowcaller`). Messenger calls require a real Chromium browser with WebRTC (`Rsys`), which needs **1 GB–2 GB RAM** and a **persistent `/data` disk** so your login cookies are never wiped on restart.

## Best Free, No-PC Hosting Options (Zero Freezing, Permanent Login)
1. **ClawCloud Run (`run.claw.cloud`) — No Credit Card Needed**
   - Gives **$5/month recurring free credit** (requires GitHub account older than 180 days).
   - Deploy `CloudBrowser/` via Docker, set RAM to **1–2 GB**, and mount a persistent volume at **`/data`**.
   - `server.mjs` automatically detects `/data` and raises Chromium's V8 memory cap to prevent GC freezes and keeps your Messenger login saved permanently in `/data/chrome-profile/saved_cookies.json`.

2. **Oracle Cloud Always Free — Strongest Forever Free**
   - Up to **4 ARM cores / 24 GB RAM**, always on (never sleeps), permanent disk at `/data`.
   - Requires a credit card for identity verification only ($0 charged).
