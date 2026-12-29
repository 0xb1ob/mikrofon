# Contributing to Mikrofon

Keep a change focused on one behavior. Describe the macOS version, the steps you tried, and the expected result. Use invented dictation examples and remove personal dictionary entries, API keys, hostnames, and clipboard contents before sharing a report.

## Build and test

Use full Xcode with Swift 6. The app targets macOS 14 and later. From a checkout, run the following commands.

```sh
Scripts/test.sh
Scripts/test.sh -c release
Scripts/build.sh
```

The tests run locally with synthetic input, a loopback WebSocket, and an isolated pasteboard. They do not need an account or a working microphone. The app bundle is in `.build/Mikrofon.app`. Set `MIKROFON_SIGN_IDENTITY=-` for an ad hoc build.

## Optional tests

- **Electron delivery** — Run `Scripts/test-delivery.sh` while your desktop is idle. This needs Accessibility permission, Node.js, and npm. The script installs Electron in `.build`, briefly focuses a test window, uses the real clipboard, and checks content, paste events, and confirmation. It restores the clipboard when the test string is still present. Avoid running it while you have sensitive clipboard contents.
- **Local cleanup** — Follow the [cleanup benchmark](Docs/cleanup-benchmark.md) to compare the Instant rules against Apple's on-device Foundation Models CLI. This requires the optional system model.
- **Live transcription** — See [latency tests](Docs/latency.md). These probes are billable. They use macOS speech synthesis, the default OpenAI endpoint, and its saved key even if you have selected another provider in Settings. The `--cleanup` flag also tests the configured default chat model against fixed text.

## Before opening a pull request

Add a regression test when changing timing, cleanup, or delivery. In particular, check that cancellation prevents delivery, partial transcripts never paste, and changing focus results in clipboard-only delivery. Keep generated apps, signing files, credentials, audio, and benchmark outputs out of commits.

Please use [private reporting](SECURITY.md) for security issues.
