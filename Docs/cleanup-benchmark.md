# Comparing cleanup modes

The benchmark runs on fixed text. It compares Mikrofon’s Instant rules with Apple’s on-device system model through the Foundation Models CLI. The CLI is optional and is used only for this benchmark. The app ships with no local model server.

## Run locally

Use a Mac with full Xcode, Python 3, and the Apple Foundation Models CLI. Check that the system model is available.

```sh
/usr/bin/fm available
Scripts/benchmark-cleanup.sh
```

The benchmark reads [synthetic inputs](../Tests/CleanupBenchmark/cases.json) and the public defaults in [Cleanup.swift](../Sources/Mikrofon/Cleanup.swift). It uses a private Unix socket for the local server. It never opens the microphone, reads saved keys, changes settings, or submits a request to OpenAI.

## Read the results

The runner writes prompts, per-case output, timing data, and summaries to `.build/cleanup-benchmark/results.json`. Keep that file private if you experiment with your own inputs.

| Variant | What it measures |
| --- | --- |
| Instant | Optimized Swift cleanup and dictionary matching |
| Respond | A separate `fm respond` process with the full instructions |
| Serve | The full instructions over a local streaming session |
| Short | A compact prompt using the raw input |
| Guided | Instant output with a short editing prompt and separate examples |

Five cases appear in the full prompt. Score them separately from the ten new cases that require edits and ten that should stay unchanged. Exact matches count even small punctuation differences as misses. Review the individual outputs for changed meaning, omitted words, and questions answered instead of transcribed.

For each model variant, the runner excludes one warm-up and times 25 requests. Instant has 25 measured passes after warm-up. Times are milliseconds. The first streamed text may arrive well before the complete result needed for a single paste. These are cleanup timings only.
