<p align="center">
  <img src="Docs/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Mikrofon</h1>
<p align="center"><strong>Hold a shortcut, speak, and release to paste.</strong></p>
<p align="center">Native macOS menu bar app · Swift and SwiftUI · macOS 14+ · <a href="LICENSE">MIT</a></p>

<p align="center">
  <img src="Docs/widget.png" width="480" alt="The floating widget shows ready, listening, transcribing, cleaning, pasted, and copied states.">
</p>

Mikrofon streams speech while you talk. When you finish, it pastes the final transcript into the same focused text field. With no editable field or a change of focus, the text stays on the clipboard. The small floating widget moves with a drag and never takes keyboard focus.

[Install](#install) · [First dictation](#first-dictation) · [Privacy](#privacy) · [Troubleshooting](#troubleshooting) · [Releases](https://github.com/0xb1ob/mikrofon/releases)

## Install

Build from source on a Mac with macOS 14 or later and full Xcode with Swift 6. Open Xcode once to finish setup. Quit any previous copy of Mikrofon before installing.

```sh
git clone https://github.com/0xb1ob/mikrofon.git
cd mikrofon
Scripts/build.sh --install
open "$HOME/Applications/Mikrofon.app"
```

The app has no third-party runtime dependencies. The script installs into `~/Applications` and uses a local Apple Development signing identity when available. Otherwise it signs ad hoc. After rebuilding, macOS may ask you to grant permissions again.

## First dictation

1. Click the waveform in the menu bar and choose **Settings → Connection**. Enter an OpenAI API key and click **Save connection**. Usage may incur charges from your provider.
2. In **General**, allow microphone access. To paste automatically, enable Mikrofon in **System Settings → Privacy & Security → Accessibility**. You can also use clipboard-only delivery.
3. Click inside a text field, hold **Control + Option + Space**, say a sentence, then release. Tap the same shortcut twice for hands-free dictation, once to start and once to finish.

| Control | What it does |
| --- | --- |
| Hold the shortcut | Records until you release it. The default treats a press of at least 320 ms as a hold. |
| Tap the shortcut | Toggles recording. **General** also offers dedicated Hold and Toggle modes. |
| Click the widget | Starts or finishes dictation. Drag to move it, or right-click for options and cancellation. |
| Change the shortcut | Click the current shortcut in **General**. Use a key combination, function key, Right Option, or Right Command. Single modifiers need Accessibility access. |

The version and build number appear under **Mikrofon** on every Settings page. The menu and **General** show timing for the last result.

## Cleanup and vocabulary

| Mode | Behavior |
| --- | --- |
| **Instant** (default) | Removes common hesitation sounds and fixes spacing and punctuation on your Mac. No extra API request. |
| **Off** | Keeps the transcript with dictionary spelling corrections. |
| **AI** | Sends text and editable instructions to a chat model at the same endpoint. Falls back to Instant on failure. |

Under **Dictionary**, enter one spelling per line. Use an arrow when a spoken phrase should always be replaced.

```text
SwiftUI
Mikrofon
git hub → GitHub
```

Longer phrases take priority. Replacements run once. The first 100 eligible spellings also guide recognition on supported models. Put ambiguous terms in the optional context instead of creating unconditional replacements.

AI cleanup supports `{{context}}`, `{{vocabulary}}`, and `{{agentName}}` in its instructions. **Start AI cleanup at key release** can hide part of the wait. If the final transcript differs from the draft, the app discards that result and may make a second billable request.

## Connections

The default is [GPT-Live-Transcribe](https://developers.openai.com/api/docs/models/gpt-live-transcribe) with **Minimal** delay. Use an OpenAI-compatible base URL including its API version, such as `https://api.openai.com/v1`. Choose models the provider supports. Remote services require HTTPS. A loopback server can use HTTP without a key.

| Feature | Required endpoint |
| --- | --- |
| Live dictation | [Realtime transcription](https://developers.openai.com/api/docs/guides/realtime-transcription) over WebSocket at `/realtime?intent=transcription` |
| File upload | Multipart WAV at `/audio/transcriptions` after recording stops |
| Optional AI cleanup | Chat Completions at `/chat/completions` |

A service that supports chat alone cannot transcribe audio. Mikrofon never silently switches providers. See [streaming and latency](Docs/latency.md) for packet timing and measurement instructions.

## Privacy

- The microphone opens only during dictation. Audio goes to the configured transcription provider. **Instant** runs locally after transcription. Mikrofon keeps no audio files, transcript history, or text logs during normal use.
- **Keep the connection warm** can send context and spelling hints before you speak, including at launch and wake. It can reuse the connection for up to 15 idle minutes. Disable it to connect on demand.
- Dictation text is placed on the system clipboard and stays there after a paste. Clipboard managers and sync services may retain it. Empty or cancelled turns leave the clipboard alone. Cancellation cannot recall data already sent.
- Mikrofon checks the focused control and caret coordinates without reading the document. It avoids pasting into secure fields. A secure field still results in a clipboard copy.
- Keys are stored in macOS Keychain per endpoint. Vocabulary, context, and prompts are saved in local app preferences. Your provider’s retention policies apply to data you send.

## Troubleshooting

**The widget says Copied.** Check Accessibility permission and keep the original field focused. Some editors hide their selection. If paste is unconfirmed, check the field before pressing Command-V. Mikrofon sends the paste command only once.

**My headset changes audio mode.** Select **Automatic** under **General → Microphone**. It prefers an available built-in or wired mic and skips Bluetooth and phone inputs. With a closed laptop lid, choose a wired mic or open the lid. A manual choice affects only Mikrofon.

**The connection fails.** Check the base URL, API key, model ID, and transport. For a provider with only a file transcription endpoint, choose **File upload** and a compatible transcription model.

## Development

Run `Scripts/test.sh` for offline tests with synthetic audio, a loopback WebSocket, and an isolated pasteboard. Run `Scripts/build.sh` for a local app in `.build/Mikrofon.app`. See [contributing](CONTRIBUTING.md) for optional desktop and provider tests, [cleanup benchmarks](Docs/cleanup-benchmark.md) for on-device experiments, and [security reporting](SECURITY.md) for private reports.

[MIT License](LICENSE)
