# Phase 0 results

Date: 2026-12-17 · Machine: Apple M4, 16 GB, macOS 27.2.1, Swift 6.4 (Command Line Tools, no Xcode)

Proposal: [architecture-proposal.md](architecture-proposal.md) · approved 2026-12-17 ([shared doc](https://claude.ai/artifact/29GgbXiaF77HTUk3GYodKv))

## Decisions taken (open questions answered with the recommended defaults)

| Question | Decision |
|---|---|
| Minimum macOS | macOS 26 (uses `SpeechAnalyzer`, current SwiftUI) |
| Distribution | Notarised direct download; no Mac App Store sandbox |
| Editing model | Scene-based for v1 |
| Local voice | Apple system voice as the free default; cloud TTS optional |
| Talking head | User's own recordings only in v1 |
| Use | Keep a commercial release possible: only open-licence fonts and own assets |

Revisit any of these before Phase 1 if they are wrong.

## Results

### Spike 1 — Web view frame capture → MP4: **pass**

`swift run spike-render <template> <1080|portrait|4k> <h264|hevc|prores>`

| Run | Speed | Per frame (seek+snapshot / draw+encode) | Peak memory (app / WebKit helpers) |
|---|---|---|---|
| diagram 1920×1080 HEVC | 209 fps, 6.9× realtime | 1.4 / 1.7 ms | 113 / 82 MB |
| diagram 1080×1920 H.264 | 207 fps, 6.9× | 1.5 / 1.7 ms | 113 / 76 MB |
| title 1920×1080 HEVC | 213 fps, 7.0× | 1.3 / 1.5 ms | 110 / 76 MB |
| diagram 3840×2160 HEVC | 62 fps, 2.1× | 5.0 / 8.0 ms | 418 / 83 MB |
| diagram 1920×1080 ProRes 4444 (alpha) | 162 fps, 5.4× | 3.8 / 0.7 ms | 79 / 137 MB |

- Deterministic: re-seeking the same time after other frames gives byte-identical pixels in every run.
- Output is exactly the requested pixel size (CSS px = output px via `pageZoom = 1/backingScale`).
- ProRes 4444 carries real alpha (`yuva444p12le`); partial opacity survives (checked over a solid colour).
- A 60 s 1080p30 motion video would render in about 9 s; the proposal's target was 2–3 minutes.
- The fallback renderers in the proposal are not needed.

Lesson: WebKit throws on top-level `const top` (it shadows `window.top`) and the page then never signals ready. The renderer now reports page errors instead of timing out; the template linter should ban window-global names.

### Spike 2 — Transparent overlay over footage → MP4: **pass**

`swift run spike-overlay <footage> <overlay.mov> [1080|portrait]`

- Custom `AVVideoCompositing` with Core Image puts the ProRes 4444 graphics over H.264 footage; the presenter's audio is kept.
- 12.5 s exported in 2.0 s (6.2× realtime) at 1920×1080 HEVC, peak app memory 199 MB; 9:16 in 1.9 s, 221 MB.
- For 9:16 the 16:9 overlay is aspect-filled and cropped. The app must render overlays at the output format instead (planned).

### Spike 3 — On-device word timings: **pass**

`swift run spike-speech <audio> [--install] ["expected script"]`

- `SpeechAnalyzer` + `SpeechTranscriber` with `.audioTimeRange`, run with `--install` on 2026-12-17 (user approved). macOS reported the model as `supported` and returned no download request, so it was usable without a separate download.
- Test audio: `out/narration.aiff`, 10.7 s, made with `say` in 1.0 s (Apple local TTS works and costs nothing).
- Speed: 10.7 s transcribed in 0.47 s (23× realtime). The model runs in a system process; the app's own footprint stayed at 10 MB.
- Accuracy: 6.1% word error rate against the script, and the only error is "ClipForge" heard as "Clip Forge" (counted as two). Contextual vocabulary (`AnalysisContext`) should fix product names.
- Timing, checked against pauses found with ffmpeg `silencedetect`: word ends land within ~20 ms of the true pause; word starts come ~150 ms early (they include the lead-in). That is about 4–5 frames: fine for captions, and graphics anchored to words should key off word ends or apply a small offset.
- Captions follow the skill's rules (≤ 2 lines, ≤ 42 chars, ≥ 1 s, no overlap), but the chunker breaks mid-clause ("…every time, right / here on your Mac."). Phase 2 should break at commas and at real pauses in the audio, both of which the timings expose.
- WhisperKit comparison deferred: Apple's transcriber is accurate and fast enough that the extra dependency isn't justified for English v1.

### Spike 4 — Template JSON from models: **harness ready, no endpoints**

`swift run spike-llm` (endpoints from `CLIPFORGE_*` environment variables; see the file header)

- `ModelClient` speaks Anthropic Messages and OpenAI-compatible chat completions with plain `URLSession` — no SDKs.
- Validation enforces the skill rules that can be checked: 3–5 stages, length limits, `#RRGGBB` colours, ink/background contrast ≥ 4.5:1. One repair retry sends the errors back.
- Offline self-test passes: JSON wrapped in prose and code fences is recovered and rendered; too many nodes, low contrast and non-JSON are each rejected with a specific message.
- Not run against real models: no API keys are configured and no Ollama or LM Studio is installed.

### Spike 5 — Fish Audio narration (kik-voice): **pass**

`FISH_API_KEY=… .build/debug/spike-tts ["text"]`, then `spike-speech` on `out/narration-fish.wav`.

- Run 2026-12-17: voice `kik-voice` (state trained) found by title; 181 bytes of script → 12.2 s of 44.1 kHz WAV in 3.3 s with `s3-pro`.
- On-device transcription of the result matches the script word for word except the product name (6.1% WER, same as Apple's voice); word timings monotonic, word ends within ~70 ms of the pauses, starts ~130 ms early.
- Output is hot (mean −14.8 dB, peak −0.6 dB): the mix stage must loudness-normalise narration (for example to −16 LUFS) and leave headroom.
- Demo with the diagram render: `out/kik-voice-demo.mp4`.
- Title matching ignores case and treats `-`, `_` and spaces alike, because the voice is titled `kik-voice`.
- The key lives in `~/.zshrc`, so non-interactive shells don't see it; the app will keep it in the Keychain.
- `FishAudioTTS` (plain `URLSession`): finds the voice by title among the account's own voices (`GET /model?self=true`), synthesises WAV with `POST /v1/tts` (`model` header, default `s3-pro`; `s3-pro-free` costs $0).
- Word timings come from the on-device transcriber, the same path as every other voice. Fish also offers `POST /v1/tts/stream/with-timestamp` (SSE, per-word alignment) if transcription ever disagrees with the script.
- Pricing (docs, 2026-12-17): s3-pro $15 per million UTF-8 bytes of text, about 180,000 English words; a 60 s explainer (~140 words) costs well under a cent. Pay-as-you-go allows 5 concurrent requests.
- Voice Studio (local app, port 3900) also exposes OpenAI- and ElevenLabs-compatible speech APIs, but has no kik_voice; it remains an option for the user's local clones.

## Findings that change the plan

1. Rendering is ~40× faster than the proposal assumed. Export time is no longer a constraint; per-scene caching matters for responsiveness more than for speed.
2. 4K is viable for v1 (2× realtime, 418 MB peak).
3. Template quality is the real risk. The first templates read as "small diagram, empty frame" — exactly what the skills warn against. Phase 1 should spend its time on layouts that fill the frame (subject at ~80% width, format-aware composition for 9:16).
4. WebKit helper processes cost ~80–140 MB. One renderer instance per app, reused across scenes and formats, is the right call.

## Still to do in Phase 0

- Run spike 4 against at least one cloud model and one local model.
- Optional: test transcription on real presenter footage (accents, room noise, music beds).
- Install full Xcode before Phase 1 (needed for the app bundle, signing and Instruments).
