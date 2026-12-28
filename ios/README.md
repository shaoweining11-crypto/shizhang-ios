# 🐭粮日记 (Shizhang) · iOS Client

Source code of the iOS client for **🐭粮日记 (Shizhang)**, a self-hosted bookkeeping app. Built with SwiftUI; requires iOS 17 or later.

## About

- This repository contains **the iOS client only**. Your ledger lives on a server you deploy yourself; the client syncs with it over HTTPS. The server is not part of this repository.
- Just want to look around? Build the Debug configuration in Xcode and launch with the `-demo` argument to enter a standalone sample ledger — no server needed.
- On first launch, enter your own server address (e.g. `https://book.example.com`) and connect with a token, a username/password login, or an invite code. Credentials are stored in the device Keychain; passwords and tokens are never written to disk in plain text.

## Features

- **Multi-currency bookkeeping** — 50 fiat currencies plus USDT, with per-entry exchange-rate conversion into a base currency; refunds offset expenses, transfers count only their fees
- **Payment methods** — a fixed Cash entry on top, custom names synced and ordered per account, legacy entries stay compatible through a note-prefix marker
- **Screenshot bookkeeping** — on-device OCR (Apple Vision) parses payment screenshots, driven by iOS Shortcuts (see `Shortcuts/`); images never leave the device
- **Receipt linking**, monthly Excel export, custom category icons
- **Statistics** — category breakdown, trends, and spending budgets (progress bar turns orange at 80%, red when over)
- **Home month cards** — card art generated from the month's net spending by category
- **Sync** — encrypted local snapshot plus incremental verification; browsable offline; conflicts are resolved against server revisions, never by local guesswork
- **Multi-user** — invite-code registration, full-access / read-only tokens, and an in-app admin console for users, tokens, and backups
- **AI API management** — enable or disable the server's AI interface from the app and scope its read/write permissions; keys live only in the Keychain

## Building

1. Open `Shizhang.xcodeproj`, switch the signing team to your own, and run on a device or simulator.
2. Or run `bash ios/package-unsigned.sh` to produce an unsigned IPA and a source archive, then sign the IPA with your own certificate.

The UI uses SwiftUI's official glass materials and system components: on iOS 26 and later it uses the `glassEffect` family of APIs, with standard controls and system materials as the fallback on older versions.

## Tests

- `python3 -B ios/Tests/test-server-book.py` — local throwaway server with synthetic entries; checks version updates, permissions, the encrypted snapshot, and operation-ID recovery.
- `python3 -B ios/Tests/test-incremental-sync.py ios macos` — continuous writes, offline polling, out-of-order responses, incremental fallback, and cross-client consistency.
- Run `ShizhangUITests` in Xcode to verify navigation and per-tab state. All tests use synthetic data and never contact a real server.

## License

GPL-3.0 — see `LICENSE` at the repository root.
