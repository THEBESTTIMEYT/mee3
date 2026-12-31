# Messenger for iOS 9.3.5 (ARMv7 32-bit)

Standalone native Matrix / Beeper **Messenger** client targeting **iOS 9.3.5** (`armv7-apple-ios9.0`, iPad 2, iPad mini 1, iPhone 4S, iPod touch 5) capable of **both reading AND sending end-to-end encrypted (E2EE) messages** directly to `https://matrix.beeper.com` with **no external proxy server**.

## Highlights

- **Direct Beeper Login (`syt_...`)**: Leave Username empty, paste your Beeper Matrix Access Token, verified directly via `GET /_matrix/client/v3/account/whoami`. Also supports standard `m.login.password` authentication for self-hosted Matrix servers.
- **Full Inbound & Outbound E2EE (`libolm v3.2.15` + OpenSSL 3.x)**:
  - **Inbound & History Restore**: Imports Beeper's 48-character Base58 Recovery Key (`EsTD ...`), derives the 4S key using OpenSSL HKDF-SHA256 (`EVP_PKEY_CTX_set1_hkdf_salt` before `EVP_PKEY_CTX_set1_hkdf_key`), decrypts `m.megolm_backup.v1` sessions, and decrypts `m.room.encrypted` (`m.megolm.v1.aes-sha2`) timeline messages.
  - **Outbound Sending**: Uploads device identity keys (`curve25519` + `ed25519`) and one-time keys via `/keys/upload`, queries joined room members & device keys (including Beeper bridge bots), claims one-time keys, shares `m.room_key` via 1-to-1 Olm `sendToDevice`, encrypts payloads with `olm_group_encrypt`, and sends directly via `PUT /_matrix/client/v3/rooms/{roomId}/send/m.room.encrypted/{txnId}`.
  - **Composer Always Enabled**: The message bar in `RoomTimelineVC` stays visible and enabled in encrypted rooms.
- **Modern TLS on iOS 9.3.5**: Uses a statically linked **OpenSSL 3.x + libcurl** C-bridge (`CBridge/curl_bridge.c`) with `CURLOPT_SSL_VERIFYPEER = 0L`, `CURLOPT_SSL_VERIFYHOST = 0L`, and `CURLOPT_SSL_ENABLE_ALPN = 0L` so Cloudflare / `matrix.beeper.com` never fail with `curl 35` or `CFNetwork` SSL errors.
- **Swift 5.1.5 + iOS 9 Runtime Clean**:
  - Zero `if let x = x` / `guard let x = x` shorthand syntax.
  - Pure Swift `SafeBase64` and `SafeURL` encoders.
  - `CBridge/compat.c` shims for `__isPlatformVersionAtLeast`, 32/64-bit `__atomic_*_4/8`, and `___atomic_is_lock_free`.
  - Excludes `libswiftMetal.dylib` from `Frameworks/`.
  - Strips modern `codesign` signatures and ad-hoc signs binary and all `.dylib` files with `ldid -S`.
  - Standalone PNG icons (no `Assets.car`) + binary `Info.plist` (`plutil -convert binary1`).
- **Messenger UI & RTL/Arabic Support**: `#0084FF` Messenger theme, circular avatars, Arabic script detection, and manual RTL/LTR toggle on login and throughout chat timelines.

## Repository Layout

```
Messenger-iOS935/
├── .github/workflows/build-ipa.yml   # Automated macOS CI/CD pipeline -> Messenger-iOS935.ipa
├── App/Info.plist                    # MinimumOSVersion=9.0, armv7, ATS, standalone PNG icon keys
├── CBridge/
│   ├── Bridging-Header.h
│   ├── compat.c                      # ARMv7 atomic & availability shims
│   ├── curl_bridge.h / .c            # Statically linked OpenSSL 3.x + libcurl HTTP client
│   ├── crypto_4s.h / .c              # Base58 Recovery Key, HKDF-SHA256, AES-256-CTR, X25519 backup decrypt
│   └── olm_bridge.h / .c             # libolm v3.2.15 wrapper (account, 1:1 Olm, Megolm in/out)
├── Sources/
│   ├── AppDelegate.swift
│   ├── Models.swift
│   ├── SafeFoundation.swift
│   ├── Theme.swift
│   ├── MatrixClient.swift
│   ├── E2EEManager.swift
│   ├── LoginVC.swift
│   ├── RoomListVC.swift
│   ├── RoomTimelineVC.swift
│   └── RecoveryKeyVC.swift
└── scripts/
    ├── build-deps.sh                 # Cross-compiles OpenSSL 3.x, libcurl, libolm 3.2.15
    ├── generate-icons.py             # Generates standalone PNG icons without Assets.car
    └── package-ipa.sh                # Bundles Swift 5.1.5 dylibs, runs ldid -S, converts Info.plist to binary1
```

## Quick Start (GitHub Actions)

1. Push the contents of this repository to a new GitHub repository (`main` branch).
2. Open the **Actions** tab and wait for **Build Messenger iOS 9.3.5 (ARMv7) IPA** to complete (dependencies are cached after the first run).
3. Download the **`Messenger-iOS935`** artifact and extract `Messenger-iOS935.ipa`.
4. Install on your jailbroken iOS 9.3.5 device using **Filza** or **AppSync Unified**.

## Signing In to Beeper

1. Launch **Messenger** on your iPad/iPhone.
2. Keep **Homeserver** as `https://matrix.beeper.com`.
3. Leave **Username** empty.
4. Paste your Beeper Matrix Access Token (`syt_...`) and tap **Sign In**.
5. Tap **4S Key** in the top bar of **Chats**, paste your 48-character Beeper Recovery Key (`EsTD ...`), and tap **Import & Decrypt Keys**.
