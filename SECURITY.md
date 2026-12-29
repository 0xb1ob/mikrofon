# Reporting a security issue

Use [GitHub’s private reporting form](https://github.com/0xb1ob/mikrofon/security/advisories/new) to share a sensitive issue. Include the affected version and build, macOS version, and a minimal reproduction using invented data.

Keep API keys, recordings, real transcripts, personal dictionaries, and clipboard contents out of both private and public reports. If you accidentally publish a key, revoke it with its provider and replace it in **Settings → Connection**.

## Data boundaries

- The app stores API keys per endpoint in macOS Keychain. Never put a key in a URL or a tracked configuration file.
- Microphone permission allows the app to capture speech for the selected provider during a turn. Accessibility permission enables automatic insertion into the original focused field.
- Dictionary hints and context can reach the configured provider when a session opens. The optional AI step sends transcript text too. For local development, use synthetic inputs and the offline suite described in [Contributing](CONTRIBUTING.md).
- The system clipboard is shared with other apps. Mikrofon leaves delivered text there, including after a successful paste.
