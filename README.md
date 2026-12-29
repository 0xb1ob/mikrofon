<p align="center">
  <img src="Docs/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Mikrofon</h1>
<p align="center"><strong>Hold a shortcut, speak, and release to insert text.</strong></p>
<p align="center">Native macOS menu bar app · Swift and SwiftUI · macOS 14+ · <a href="LICENSE">MIT</a></p>

<p align="center">
  <img src="Docs/widget.png" width="480" alt="The floating widget shows ready, listening, transcribing, cleaning, inserted, and saved states.">
</p>

Mikrofon streams speech while you talk. It inserts the final text at the original cursor without changing the system clipboard. Turn on [Clipdeck](#delivery-and-clipdeck) to keep each finished dictation on the **Microphone** pinboard, even if you switch fields. The small floating widget moves with a drag and never takes keyboard focus.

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
2. In **General**, allow microphone access. For direct insertion, enable Mikrofon in **System Settings → Privacy & Security → Accessibility**.
3. Click inside a text field, hold **Control + Option + Space**, say a sentence, then release. Tap the same shortcut twice for hands-free dictation, once to start and once to finish.

| Control | What it does |
| --- | --- |
| Hold the shortcut | Records until you release it. The default treats a press of at least 320 ms as a hold. |
| Tap the shortcut | Toggles recording. **General** also offers dedicated Hold and Toggle modes. |
| Click the widget | Starts or finishes dictation. Drag to move it, or right-click for options and cancellation. |
| Change the shortcut | Click the current shortcut in **General**. Use a key combination, function key, Right Option, or Right Command. Single modifiers need Accessibility access. |

The version and build number appear under **Mikrofon** on every Settings page. The menu and **General** show timing for the last result.

## Delivery and Clipdeck

Mikrofon checks the frontmost app, focused field, and selection again when transcription finishes. It avoids password fields. Moving to a different field or moving the original selection skips insertion. It never sends Command-V or writes to the general pasteboard.

1. Install [Clipdeck](https://github.com/0xb1ob/clipdeck) with direct Mikrofon import support and finish its initial setup. Older releases without this feature display an update notice in Mikrofon. Both apps should be built with the same signing team, or both signed ad hoc.
2. Turn on **Settings → Delivery → Save to Clipdeck**. Mikrofon finds Clipdeck automatically. Each finished, nonempty dictation gets its own pin, including dictations that were inserted successfully.
3. Choose **Open Microphone in Clipdeck** in the menu bar or open the **Microphone** pinboard on the shelf. Pins stay in Clipdeck until you remove them. Mikrofon keeps no separate recent list.

Imports also work when the Clipdeck window is closed. Pausing recording in Clipdeck or excluding Mikrofon stops new imports. If insertion can’t be confirmed and the pinboard is unavailable or turned off, Mikrofon shows a temporary, selectable result. Closing it discards that text.

## Cleanup and vocabulary

| Mode | Behavior |
| --- | --- |
| **Instant** (default) | Removes common hesitation sounds and fixes spacing and punctuation on your Mac. No extra API request. |
| **Off** | Keeps the transcript with dictionary spelling corrections. |
| **AI** | Sends text and editable instructions to the selected chat model. Falls back to Instant on failure. |

**Settings → Cleanup → AI** has its own connection. Choose **Cerebras preset** to use `https://api.cerebras.ai/v1` with `inkling-2-small` and low [reasoning effort](https://inference-docs.cerebras.ai/capabilities/reasoning). Enter a Cerebras key and click **Save cleanup**. **Test** uses a sample sentence with built-in instructions and may incur API charges.

You can enter a custom OpenAI-compatible base URL and model instead. A full Chat Completions URL also works. **Use transcription** explicitly shares the transcription endpoint and key. Installations upgraded from the original single-connection version keep that choice and their saved model until changed.

Under **Dictionary**, enter one spelling per line. Use an arrow when a spoken phrase should always be replaced.

```text
SwiftUI
Mikrofon
git hub → GitHub
```

Longer phrases take priority. Replacements run once. The first 100 eligible spellings also guide recognition on supported models. Put ambiguous terms in the optional context instead of creating unconditional replacements.

Open **Instructions** in AI cleanup to edit the prompt. It supports `{{context}}`, `{{vocabulary}}`, and `{{agentName}}` in its instructions. **Start AI cleanup at key release** can hide part of the wait. If the final transcript differs from the draft, the app discards that result and may make a second billable request.

## Connections

The default transcription model is [GPT-Live-Transcribe](https://developers.openai.com/api/docs/models/gpt-live-transcribe) with **Minimal** delay. Use an OpenAI-compatible base URL including its API version, such as `https://api.openai.com/v1`. Choose models the provider supports. Remote services require HTTPS. A loopback server can use HTTP without a key.

| Feature | Required endpoint |
| --- | --- |
| Live dictation | [Realtime transcription](https://developers.openai.com/api/docs/guides/realtime-transcription) over WebSocket at `/realtime?intent=transcription` |
| File upload | Multipart WAV at `/audio/transcriptions` after recording stops |
| Optional AI cleanup | Chat Completions at `/chat/completions` |

A service that supports chat alone cannot transcribe audio. Mikrofon never silently switches providers. See [streaming and latency](Docs/latency.md) for packet timing and measurement instructions.

## Privacy

- The microphone opens only during dictation. Audio goes to the configured transcription provider. **Instant** runs locally after transcription. Mikrofon keeps no audio files, transcript history, or text logs during normal use.
- **Keep the connection warm** can send context and spelling hints before you speak, including at launch and wake. It can reuse the connection for up to 15 idle minutes. Disable it to connect on demand.
- AI cleanup sends transcript text and the expanded prompt to the cleanup provider. With early cleanup enabled, that can include an unconfirmed draft. Cancellation cannot recall a request already sent.
- Saving to Clipdeck is optional. Only the final text, time, and turn identifier travel through a local pipe. Clipdeck stores pins in its unencrypted local database. Mikrofon sends no audio or keys to Clipdeck.
- Mikrofon checks the focused control and caret coordinates without reading the document. Dictation with a secure field focused can still be saved to Clipdeck when enabled.
- Keys are stored in macOS Keychain by endpoint and purpose. An independent cleanup key stays separate even at the same base URL. Vocabulary, context, and prompts are saved in local app preferences. Your provider’s retention policies apply to data you send.

## Troubleshooting

**The widget says Saved.** The result is pinned in Clipdeck. Check the original field before reusing the pin, since some editors accept an edit without reporting the expected caret movement. Mikrofon never automatically retries an uncertain edit.

**AI cleanup used Instant.** Check the key, base URL, and model under **Cleanup → AI**, then click **Test**. A missing separate key never falls back to the transcription key.

**My headset changes audio mode.** Select **Automatic** under **General → Microphone**. It prefers an available built-in or wired mic and skips Bluetooth and phone inputs. With a closed laptop lid, choose a wired mic or open the lid. A manual choice affects only Mikrofon.

**The connection fails.** Check the base URL, API key, model ID, and transport. For a provider with only a file transcription endpoint, choose **File upload** and a compatible transcription model.

## Development

Run `Scripts/test.sh` for offline tests with synthetic audio and a loopback WebSocket. Run `Scripts/build.sh` for a local app in `.build/Mikrofon.app`. See [contributing](CONTRIBUTING.md) for optional desktop and provider tests, [cleanup benchmarks](Docs/cleanup-benchmark.md) for on-device experiments, and [security reporting](SECURITY.md) for private reports.

[MIT License](LICENSE)
