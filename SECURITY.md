# Reporting a security issue

Use [GitHub’s private reporting form](https://github.com/0xb1ob/mikrofon/security/advisories/new) to share a sensitive issue. Include the affected version and build, macOS version, and a minimal reproduction using invented data.

Keep API keys, recordings, real transcripts, personal dictionaries, and clipboard contents out of both private and public reports. If you accidentally publish a key, revoke it with its provider and replace it under **Settings → Connection** for transcription or **Settings → Cleanup → AI** for a separate cleanup key.

## Data boundaries

- The app stores API keys by endpoint and purpose in macOS Keychain. Sharing the transcription connection is an explicit setting. Never put a key in a URL or a tracked configuration file.
- Microphone permission allows the app to capture speech for the selected provider during a turn. Accessibility permission enables automatic insertion into the original focused field.
- Dictionary hints and context can reach the configured provider when a session opens. AI cleanup sends the transcript and expanded instructions to the cleanup provider. Early cleanup can send a draft as well. For local development, use synthetic inputs and the offline suite described in [Contributing](CONTRIBUTING.md).
- Mikrofon inserts text directly without changing your clipboard. It has no persistent transcript history.
- Optional Clipdeck import sends the final text, time, and turn ID to a local process via a pipe. Clipdeck keeps its pins in an unencrypted local database until you remove them. The pin can be created even when the active input is a password field.
