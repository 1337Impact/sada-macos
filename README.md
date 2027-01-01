# Sada · صدى

Push-to-talk dictation for macOS. Hold **Control + Option** in any app, speak, and release to paste at the cursor. Press **Esc** to cancel.

Sada means “echo” in Arabic. You choose where your audio goes. Connect Google AI Studio, OpenAI, Groq, or a compatible self-hosted server. No provider is configured on first launch.

[Build and run](#build-and-run) · [Provider guide](docs/usage.md) · [Privacy](#privacy) · [Contribute](CONTRIBUTING.md) · [MIT license](LICENSE)

![Sada home screen showing the Control + Option shortcut, sample dictations, and usage statistics](docs/sada.png)

## Build and run

You'll need macOS 14 or later and Xcode 16 or later with Swift 6. No API key is needed to build or run the default tests.

```sh
git clone https://github.com/1337Impact/sada-macos.git
cd sada-macos
./scripts/build_app.sh release
open Sada.app
```

The script creates an ad-hoc signed app. macOS may ask for permissions again after a rebuild. See [code signing](docs/signing.md) to use your own certificate.

## First dictation

1. Open **Settings → Add Provider**. Choose a preset or enter a compatible server URL.
2. Enter your API key, click **Connect**, review the models, then **Save**. A compatible localhost server can work without a key.
3. Allow Microphone access for recording and Accessibility access for automatic pasting.
4. Place the cursor in a text editor and hold **Control + Option** while speaking. Release to finish.

Sada stays in the menu bar when you close the window. You can switch microphones, mute playback during recording, add dictionary terms, and search your history. If transcription fails, choose a working model and retry from history. A successful retry copies the result to the clipboard.

The [provider guide](docs/usage.md) covers live captions, Clean and Verbatim styles, custom endpoints, and cost estimates. Providers may charge for use.

## Privacy

- **Audio and text.** The selected provider receives audio and, where supported, dictionary hints. Realtime modes stream immediately. Canceling cannot recall audio already sent. Gemini Live's Clean style sends the transcript for an additional formatting request. Sada doesn't switch providers automatically.
- **Local data.** Sada stores settings, transcripts, diagnostics, and failed recordings in `~/Library/Application Support/Sada/`. Provider keys are **plaintext files** under `ProviderKeys/`, restricted to your user account. They are not stored in Keychain.
- **Deletion.** Successful retries remove the saved audio. Delete individual entries or choose **History → Clear All History** to remove recordings and transcripts. To reset all local data including keys, quit Sada and delete its application support folder. This does not delete data held by a provider.
- **Prices.** Sada can fetch a public price list from GitHub daily. Disable **Update model prices online daily** in Settings to stop these requests.

## Contributing

Run `swift test` from the repository root. The [contributor guide](CONTRIBUTING.md) maps the source tree and explains formatting, optional tests, and pull requests. Please [report security issues privately](SECURITY.md).

## License

Released under the [MIT License](LICENSE).
