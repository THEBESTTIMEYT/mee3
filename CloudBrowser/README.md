# Messenger Cloud Browser & Two-Way Audio Bridge (Free for iOS 9.3.5)

Run real Facebook Messenger WebRTC calls (`https://www.messenger.com`) inside a **Render Free** Docker container (512 MB RAM, zero credit card required, sleeps after 15 min idle) with two-way live microphone & speaker streaming over TLS/HTTPS directly into the iPad iOS 9.3.5 Messenger app.

Optimized for 512 MB RAM:
- `800x540x16` virtual display (`Xvfb`, no `openbox`, no `ffmpeg`).
- Native CDP `Page.captureScreenshot` JPEG frames (quality 45).
- Single-process low-RAM Chromium flags (`--renderer-process-limit=1`, `--js-flags=--max-old-space-size=224`).

## Free 3-Step Setup (Zero PC Needed)
1. Sign up free at **render.com** (no credit card needed) and create an API key at **Account Settings -> API Keys** (`rnd_...`).
2. Inside the iPad Messenger app: **Settings -> Cloud Browser (Messenger Calls) -> Auto-Deploy on Render (Free)**, paste your `rnd_...` API key + GitHub repo URL (containing `CloudBrowser/`).
3. Wait ~3–5 minutes for the first Docker build to finish, log into `messenger.com` once on the screen, and call any Messenger friend!
