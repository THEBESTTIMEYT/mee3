---
title: Messenger Cloud Browser Call Bridge
emoji: 📞
colorFrom: blue
colorTo: purple
sdk: docker
app_port: 7860
pinned: false
---

# Messenger Cloud Browser & Two-Way Audio Bridge (Free for iOS 9.3.5)

Run real Facebook Messenger WebRTC calls (`https://www.messenger.com`) inside a free cloud Chromium container (Hugging Face Spaces: 2 vCPU, 16 GB RAM, zero credit card required) with two-way live microphone & speaker streaming over TLS/HTTPS (port 443/7860) directly into the iPad iOS 9.3.5 Messenger app.

## Free 3-Step Setup (Zero PC Needed)
1. Sign up free at **huggingface.co** (no credit card needed) -> **Create New Space** -> choose **Docker (Blank)**.
2. Upload the 3 files from `CloudBrowser/` (`README.md`, `Dockerfile`, `server.mjs`). (Optional: add Space Secret `BRIDGE_TOKEN` for password protection.)
3. Copy your Space URL (`https://yourname-spacename.hf.space`) into **Settings -> Cloud Browser (Messenger Calls)** inside the iPad app, log into `messenger.com` once on the screen, and call any Messenger friend!
