# Streaming and latency

Mikrofon measures transcription time from the stop action to the final transcript. The time you spend speaking overlaps network setup and processing. Cleanup and editor confirmation follow the final transcript.

## How the audio travels

1. Core Audio captures mono PCM16 at 24 kHz. Each input callback hands off 20 ms of audio. Device setup and disposal run away from the UI thread.
2. Realtime normally groups four buffers into an 80 ms network write. The last partial group flushes when you stop. There is no wait for silence.
3. For GPT-Live-Transcribe at OpenAI, buffered audio can follow the session configuration on the authenticated WebSocket while acknowledgement is in transit. Other endpoints wait for acknowledgement before receiving audio.
4. A single writer drains the queue before committing. The commit always waits for session acknowledgement. Only a final transcript matching the committed item goes to delivery. A dropped connection can be retried once before commit.
5. Instant reuses its dictionary matcher and cleanup rules. Delivery writes the clipboard, checks that the original editable field still has focus, and issues at most one paste. A matching caret movement confirms the paste.

**Keep the connection warm** prepares a session at launch, after setup, or on wake, when permitted. A connection is reused for up to 15 idle minutes. A provider can close it sooner. No audio is recorded to keep a session warm.

## Measure on your connection

The following optional probes use a saved OpenAI key and send synthesized speech to OpenAI. They incur API usage. The scripts never use the microphone. Run the [offline tests](../CONTRIBUTING.md) first.

```sh
Scripts/probe.sh --short --twice
Scripts/probe.sh --short --after-idle
Scripts/probe.sh --prewarm --technical --twice
```

Compare `end-to-final` across repeated runs. For the first command, the first turn begins with a fresh connection and the second tries to reuse it. The second command inserts a 250-second pause. The third uses a longer sentence after prewarming.

Track the connection-ready time, first partial text, and final result separately. Repeat with the same phrase, language hints, and connection. Compare medians for fresh and reused sessions separately, and check for missing words. Short utterances tend to reveal more of the initial setup time.
