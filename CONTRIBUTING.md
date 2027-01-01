# Contributing to Sada

For a bug, include the smallest reproducible example you can share. For a larger change, open an issue first so we can discuss the behavior and tradeoffs. Use synthetic speech and redact recordings, transcripts, private endpoints, and keys.

## Local development

Fork the repository, clone your fork, and create a branch from `main`. Use macOS 14 or newer and Xcode 16 or newer. Open `Package.swift` in Xcode or work from the terminal.

```sh
git switch -c fix/short-description
swift test
./scripts/build_app.sh debug
open Sada.app
```

The app uses your normal Sada data directory. Use a separate macOS account for manual tests that could change existing data. See [signing](docs/signing.md) if permissions reset after rebuilding.

## Where to start

| Area | Code |
| --- | --- |
| Window, menu bar, recording overlay and settings | [SadaApp](Sources/SadaApp) |
| Recording lifecycle, retries and transcription | [Engine](Sources/SadaCore/Engine) |
| Provider requests, prompts and streaming | [API](Sources/SadaCore/API) |
| Capture, conversion and output mute | [Audio](Sources/SadaCore/Audio) |
| Shortcut handling and pasting | [Hotkey](Sources/SadaCore/Hotkey) and [System](Sources/SadaCore/System) |
| History, credentials and cost estimates | [Storage](Sources/SadaCore/Storage) and [Pricing](Sources/SadaCore/Pricing) |
| Unit and integration tests | [SadaCoreTests](Tests/SadaCoreTests) |

Keep UI state in SwiftUI and put testable behavior in SadaCore. For example, when fixing a provider response, add a redacted fixture to a client test and run `swift test --filter GeminiClientTests` for Gemini changes.

## Before opening a pull request

- Add a regression test for a bug or cover new behavior. Keep default tests independent of accounts and live services.
- Format changed files with `swift format format -i path/to/File.swift` using Swift 6.2. The repository uses four spaces and a 120-column target.
- Run `swift test` and `./scripts/build_app.sh release`. CI runs these checks on macOS.
- Describe the user-visible change and the checks you ran. Include a redacted screenshot for UI changes. Flag changes to stored data, network requests, or permissions.

## Optional checks

**WebSocket fixture.** From the root, run `uv run --no-project --with 'websockets>=14' python scripts/test_realtime.py`. This starts a loopback server on port 18771 and runs the Swift suite against it.

**UI tests.** With Python 3.9+ and full Xcode installed, regenerate the ignored project after adding Swift files or changing signing settings.

```sh
python3 scripts/generate_xcode_project.py
xcodebuild test -project Sada.xcodeproj -scheme Sada -destination 'platform=macOS' -derivedDataPath .build/XcodeDerivedData
```

**Live providers.** These tests send audio and can incur charges. Copy `.env.example` to `.env` and fill in only the group you need. Use a synthetic 16 kHz mono PCM WAV saying “Please write a report.” Export the variables in a subshell with `(set -a && . ./.env && swift test)`. Never commit credentials or recordings.

The separate `./scripts/test_live_models.sh` smoke test synthesizes speech and calls Google models using `SADA_TEST_API_KEY`, `GEMINI_API_KEY`, or your saved Google key. The full `./scripts/verify_all.sh` also runs this paid smoke test and UI tests.
