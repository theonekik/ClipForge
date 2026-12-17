# ClipForge — Architecture Proposal (for review)

Status: draft for review · No implementation started · 2026-12-16

Reference material reviewed: `iart-ai/explainer-video-skills` (6 skills, 3 scripts, MIT) and `iart-ai/talking-head-skills` (1 skill + Node pipeline). Both are treated as creative and procedural reference, not as code to embed.

---

## 1. Summary of recommendations

| Decision | Recommendation |
|---|---|
| App | Native macOS app: Swift + SwiftUI, Apple Silicon only |
| Media engine | AVFoundation (composition, playback, export) + VideoToolbox hardware encoding |
| Motion graphics | **Parameterised HTML/SVG scene templates** (GSAP-style timelines, seekable), rendered frame by frame in **one reused off-screen WKWebView** — no Node, no Remotion, no bundled Chromium |
| Editing model | **Scene-based**, not a multi-track NLE. A video is an ordered list of scenes (motion, presenter, hybrid) plus a caption track and an audio track |
| AI usage | AI fills **structured JSON** (script, storyboard, template parameters). It does not write render code in v1 |
| Model layer | Two adapters only: **Anthropic** and **OpenAI-compatible** (covers OpenAI, NVIDIA NIM, Ollama, LM Studio, MLX server). Per-task model routing in settings |
| Speech | Local by default: Apple on-device transcription (or WhisperKit) for word timings; Apple speech synthesis for local TTS; cloud TTS optional |
| Talking head | v1 works with **existing presenter recordings**. AI avatar generation is a later, optional, paid plug-in |
| Storage | Project is a `.clipforge` package folder; renders cached per scene by content hash; media streamed from disk, never held in RAM |

The core idea: **everything a user needs to edit and render works with no AI and no paid service.** AI is an accelerator layered on top of a deterministic, template-driven engine.

---

## 2. Requirements → capabilities

### 2.1 Capabilities needed

**Project & editing (no AI)**
- Create/open/save projects; autosave; crash-safe.
- Scene list editor: add, reorder, trim, duplicate scenes; pick a template; edit its fields (text, numbers, colours, timings).
- Format presets: 16:9 (YouTube), 9:16 (Shorts/Reels/TikTok), 1:1, 4:5. Safe-area guides per platform.
- Style system per project: palette, fonts, easing, caption style (the skills' "one look" rule made into a setting).
- Preview player with scrubbing; export to H.264/HEVC MP4 with progress, cancel and resume.

**Animated explainer**
- Template library adapted from the skills: kinetic title/keyword, diagram node→edge→label reveal, flowing connector, bar/line chart, count-up number, comparison/split, process steps on one stage, whiteboard draw-on, isometric stack/exploded view, end card/CTA, lower third.
- Narration: record your own VO, import audio, or generate TTS. Scene length derived from VO duration.
- Captions synced to narration (word timings).

**Talking-head**
- Import presenter footage (iPhone/camera/screen recording), including HEVC, VFR, HDR.
- On-device transcription with word timings → editable transcript → captions (styles, word highlight, ≤2 lines, ≤42 chars).
- Overlays anchored to spoken words: keywords, lower thirds, diagrams, B-roll cutaways.
- Face-aware reframe 16:9 → 9:16 / 1:1 (Apple Vision face tracking).
- Optional: silence/filler trimming from the transcript (v1.1).

**Hybrid**
- Mix presenter scenes and full-frame motion scenes in one sequence; picture-in-picture/split layouts (presenter + graphic).

**AI layer (optional)**
- Idea/topic → one-line core message → script (problem → stakes → solution → how → payoff) → storyboard → scene JSON.
- Transcript → overlay suggestions ("put a diagram here", "highlight this number").
- Caption cleanup, title/hook suggestions per platform.
- Visual review: render a contact sheet, ask a vision model to flag slide-like, empty or clipped frames.
- Per-task model assignment.

### 2.2 Requirement interpretations (assumptions)
- **"NVIDIA" = NVIDIA's hosted model API (NIM / build.nvidia.com)**, which is OpenAI-compatible. Macs have no NVIDIA GPU, so local NVIDIA inference isn't applicable.
- **"Local models"** = models served by Ollama, LM Studio or an MLX server on the same Mac.
- **Talking-head v1 = user's own recordings.** No synthetic avatars or voice cloning in v1.
- **English first**; the architecture doesn't block other languages.
- **Single user, single machine.** No accounts, sync or collaboration.

---

## 3. Architecture

### 3.1 Why native Swift, and why not Remotion/Electron

The skills assume a Node + Remotion + headless Chromium + Playwright + ffmpeg toolchain. Reproducing that inside an app means 2–3 Chromium instances, a Node runtime and npm dependencies. On 16 GB that competes directly with a local LLM (5–9 GB) and 4K footage decoding, and it's the most common source of instability (orphaned Chrome processes, version drift).

Native Swift gives:
- Hardware decode/encode (VideoToolbox) and zero-copy pixel buffers via AVFoundation/Core Image.
- One WebKit content process (system-managed) instead of bundled Chromium, used only as a graphics rasteriser.
- Apple frameworks for transcription, speech synthesis and face tracking at no dependency cost.
- Small idle footprint and normal macOS app lifecycle.

Trade-off: Remotion's React compositions from the skills can't be dropped in. They're re-expressed as HTML/SVG timeline templates, which the skills already use for their "light tier" (diagram, whiteboard, isometric).

### 3.2 Component overview

```
┌──────────────────────── SwiftUI app ────────────────────────┐
│ Project browser · Scene editor · Transcript/caption editor   │
│ Preview player · Export panel · Settings (models, keys)      │
└──────────────┬───────────────────────────────┬───────────────┘
               │                               │
      ┌────────▼────────┐             ┌────────▼─────────┐
      │  Project model  │◄────────────│   AI Orchestrator │
      │ (Codable JSON)  │  validated  │ task → model      │
      └───┬─────────┬───┘   JSON      │ prompts from      │
          │         │                 │ adapted skills    │
 ┌────────▼──┐ ┌────▼──────────┐      └────────┬──────────┘
 │ Scene     │ │ Media services│               │
 │ renderer  │ │ transcription │      ┌────────▼──────────┐
 │ (WKWebView│ │ TTS, Vision   │      │ Provider adapters │
 │  + tmpl)  │ │ reframe, probe│      │ Anthropic ·       │
 └────┬──────┘ └────┬──────────┘      │ OpenAI-compatible │
      │ frames      │                 └───────────────────┘
 ┌────▼─────────────▼──────────────┐
 │ Composition & export (AVFoundation,│
 │ Core Image compositor, VideoToolbox)│
 └────────────────────────────────────┘
```

### 3.3 Scene renderer (the key technical component)

- Each template is a self-contained HTML file with inline SVG/CSS and one master timeline exposing `seek(t)` and `duration` — exactly the skills' `?t=N` seek-harness pattern, made into a contract.
- Templates receive parameters as JSON (text, data, palette, fonts, timings). A JSON Schema per template validates AI output and drives the inspector UI.
- **Preview**: the WKWebView plays the timeline live.
- **Export**: for each frame, `seek(frame / fps)` → snapshot (transparent background when used as an overlay) → `CVPixelBuffer` → written straight to an `AVAssetWriter`. Frames are streamed, never accumulated.
- Motion scenes render to a cached intermediate per scene (HEVC for full-frame, ProRes 4444 when alpha is needed for overlays). Cache key = hash(template version, params, format, style). Editing one scene re-renders only that scene.
- Final export composes cached scene clips + presenter footage + audio + captions with `AVMutableComposition` and a Core Image compositor, then encodes with VideoToolbox.

Fallback if snapshot throughput or fidelity is inadequate (validated in Phase 0): render the same templates natively with Core Animation/Core Graphics for the simpler templates, or use an on-demand headless browser helper only during export.

### 3.4 AI orchestration

- **Structured output only (v1).** Each AI task has a JSON schema; output is validated and repaired (one retry with the validation error), then shown to the user as editable fields. Never auto-applied silently.
- **Tasks** (each routable to a different model):
  | Task | Needs | Good fits |
  |---|---|---|
  | Script & storyboard | reasoning, writing | Claude, GPT, NVIDIA-hosted large models; local 14B+ acceptable |
  | Scene planning (pick template + params) | reliable JSON | any model with JSON mode; local 7–14B workable |
  | Caption cleanup, titles, hooks | light | local small model |
  | Visual review of contact sheets | vision | Claude, GPT; local VLMs (e.g. Qwen-VL class) optional |
- **Prompts** are adapted from the skills' creative rules (see §4), versioned inside the app.
- **Memory discipline for local models**: before a render, ask Ollama/LM Studio to unload (e.g. `keep_alive: 0`); don't run local inference and export concurrently. Show the user which model is loaded.
- **Keys** stored in the macOS Keychain; never written to project files.

### 3.5 Speech & vision services
- **Transcription**: Apple on-device speech APIs (newer macOS releases include a long-form transcriber with timings) as default; WhisperKit (Core ML Whisper) as the higher-accuracy option. Both local and free. Decide in Phase 0.
- **TTS**: Apple speech synthesis (local, free, modest quality). Optional cloud: OpenAI TTS, ElevenLabs. Optional local neural TTS (e.g. Kokoro) evaluated later — it adds a model download and runtime.
- **Reframe**: Vision face/body tracking → smoothed crop path → applied in the compositor.
- **Media probe**: AVFoundation replaces `probe-mp4.sh` (resolution, fps, codec, duration assertions on export).

### 3.6 Project format
```
MyVideo.clipforge/
  project.json        # scenes, style, format, captions, audio refs, AI history
  media/              # imported footage/audio (copied by default; option to reference)
  cache/scenes/       # rendered scene intermediates keyed by hash (deletable)
  cache/proxies/      # low-res proxies for 4K/HDR footage (deletable)
  exports/
```
Plain JSON, human-readable, diff-able, recoverable. Caches can always be rebuilt.

### 3.7 Reliability & memory practices
- One render job at a time through a single actor-based queue; cancellable; resumable at scene granularity.
- Stream frames to disk; bounded pixel-buffer pools; no "load whole video" paths.
- Proxies for 4K/HDR/VFR sources; HDR tone-mapped to SDR in the compositor (or kept HDR for HEVC export later).
- Autosave + atomic writes; project schema versioning with migrations.
- No background daemons; nothing runs when no project is open.
- Instruments-based memory budgets checked per phase (targets in §7).

---

## 4. Reuse from the reference repositories

### 4.1 Reuse / adapt (MIT — keep attribution in About/licences)
| Source | What we take | How |
|---|---|---|
| explainer-video | Story arc (problem → stakes → solution → how → payoff), runtime shares, VO pacing 2.3 words/s, "one core idea", one analogy, "a film not slides", text budget (~6 words/beat), subject fills ~80% of frame, no chrome | System prompts for script/storyboard tasks; lint rules in the scene editor; default template layouts |
| explainer-video | Caption rules (≤2 lines, ≤42 chars, ≥1 s, gone before next) | Caption engine defaults and validator |
| diagram-animation | Reveal order nodes → edges → labels, focus+context dimming, flowing connector, bar grow, line draw, count-up, easing table | Diagram & chart templates |
| whiteboard-animation | Stroke draw-on via dash offset, hand-follows-tip using point-at-length, one element per VO beat, erase/wipe grammar | Whiteboard template (we must create our own hand asset and line-art set) |
| isometric-animation | True-iso transform, per-face shading rule, bottom-up stagger, exploded view, small camera drift | Isometric templates |
| wrapped-video | 9:16 safe area (clear top 12% / bottom 18%), big-number counter, crescendo ordering | Shorts presets and stat templates |
| repo-launch-video | "Facts file" discipline: every on-screen claim traceable to a source | Optional "fact check" pass for AI-generated scripts (later) |
| All skills | Verify loop: stills in every beat → contact sheet → inspect | Built-in "Review" step; optional vision-model critique |
| talking-head pack | Scene kinds `talking` vs `motion`; on-camera lines for hook/observation/close, graphics explain the rest; keep overlays off the face; graphics may lead spoken anchor by ~6 frames; use measured timings, not estimates | Hybrid scene model and overlay timing rules |

### 4.2 Not reused
- Remotion, Node, npm, `npx`-downloaded Playwright, bash scripts → replaced by native equivalents.
- fal MiniMax H3 + ElevenLabs as required dependencies → avatar generation becomes a later optional plug-in.
- The skills' agent-writes-code workflow → replaced by template + JSON in v1 (see §6.1).
- iart.ai branding, names and copy.

### 4.3 Must be built independently
Project model and editor UI, template runtime and frame capture, composition/export pipeline, caption engine, transcript editor, reframe, provider adapters and task routing, prompt set, all visual assets (templates, hand drawing, icons, fonts selection), settings/keychain, packaging and notarisation.

---

## 5. First version (v1) vs later

### 5.1 v1 scope
1. Projects, scene-based editor, style system, 4 format presets with safe-area guides.
2. ~10–12 templates: title/keyword, lower third, diagram reveal, flowing process, bar chart, count-up stat, comparison, whiteboard draw-on (simple line art set), isometric stack, end card, caption styles (3).
3. Narration: record VO in-app, import audio, Apple TTS; optional one cloud TTS.
4. Talking-head: import, local transcription, editable transcript → captions, keyword/lower-third overlays anchored to words, face-aware reframe to 9:16.
5. Hybrid: presenter and motion scenes in one sequence; presenter + graphic split/PiP layout.
6. AI (optional): Anthropic + OpenAI-compatible adapters (OpenAI, NVIDIA NIM, Ollama/LM Studio); idea → script → storyboard → scenes; transcript → overlay suggestions; per-task model routing.
7. Export: H.264/HEVC MP4 up to 1080p (4K for 16:9 if Phase 0 shows acceptable render times); review contact sheet.

### 5.2 Explicitly not in v1
- Multi-track timeline / general-purpose NLE features.
- AI writing freeform animation code (custom HTML scenes).
- AI avatars, lip-sync, voice cloning.
- Stock B-roll search / AI image or video generation (v1 supports the user's own B-roll files).
- Batch/personalised videos (wrapped), repo-launch videos.
- Silence/filler auto-cut (candidate for v1.1).
- Multi-language UI and captions beyond what the transcriber supports out of the box.
- Publishing/uploading to platforms.

### 5.3 Future enhancements (ordered by likely value)
1. Silence/filler trimming and jump cuts from transcript.
2. Freeform "custom scene" mode: strong model writes a template against the same `seek(t)` contract, validated by render + vision review.
3. B-roll: stock API search (e.g. Pexels), auto-placement from transcript.
4. Local neural TTS; cloud voice cloning with explicit consent flow.
5. AI avatar presenter (fal/H3 or successors) as an optional paid plug-in.
6. Batch rendering from CSV (wrapped-style) and repo-launch from a Git repo.
7. Template marketplace/import of skill packs as template sources.
8. HDR export, 4K 9:16, multi-language captions and translation.

---

## 6. Technical challenges, dependencies, costs, limitations

### 6.1 Key challenges and mitigations
| Risk | Why it matters | Mitigation |
|---|---|---|
| WKWebView frame capture speed/fidelity | Snapshot per frame may be slow; fonts/timing must be deterministic | Phase 0 spike measuring 1080p/4K fps; fonts embedded; single master timeline; fallback renderers (§3.3) |
| Alpha overlays | Overlays need transparency over footage | Transparent web view + ProRes 4444 intermediates; spike in Phase 0 |
| Local model quality | 7–14B models are unreliable at code and long reasoning | Templates + JSON schemas + validation/repair; route hard tasks to stronger models when the user opts in |
| 16 GB memory pressure | Local LLM (5–9 GB) + 4K decode + web rasteriser | Serialise LLM and render; unload models before export; proxies; bounded buffer pools |
| Phone footage | VFR, HEVC, HDR, rotation metadata | Normalise on import (proxy), tone-map HDR, honour preferred transform |
| Caption sync | Word timings must match the final edit | Single timing source (transcript/TTS timings) drives cuts and captions, as the skills prescribe |
| Template authoring effort | The look of the product depends on template quality | Budget real design time; start with fewer, better templates |
| Scope creep toward an NLE | Timeline editors are enormous | Scene-based model is a deliberate constraint |

### 6.2 Dependencies
- Required: macOS SDK frameworks only (SwiftUI, AVFoundation, VideoToolbox, Core Image, WebKit, Vision, Speech, AVSpeechSynthesis, Security/Keychain).
- Bundled: a small animation library for templates (GSAP is free incl. commercial use since 2025 — confirm licence at build time; or a tiny in-house timeline to avoid it), open-licence fonts.
- Optional, user-installed: Ollama or LM Studio (local models); WhisperKit model files (if chosen); API keys for Anthropic / OpenAI / NVIDIA / ElevenLabs.
- Third-party Swift packages kept to a minimum (WhisperKit is the only likely one).

### 6.3 Costs
- Running ClipForge with local models: **$0** per video.
- Cloud LLMs: script + storyboard + scene planning for a 60 s explainer is in the tens of thousands of tokens; with vision review, typically cents to low single-digit dollars per video at current list prices (verify per provider).
- NVIDIA hosted API: has offered free developer credits; production pricing varies by model — verify.
- Cloud TTS: optional subscription/usage pricing (ElevenLabs, OpenAI).
- AI avatar generation (future): per-second video generation charges — the most expensive item; must always be opt-in with a pre-run estimate.
- Distribution: Apple Developer Program (US$99/year) for signing and notarisation.

### 6.4 Limitations to expect
- Template-driven v1 will look consistent but less bespoke than the skills' hand-built films.
- Apple's built-in TTS is clearly synthetic; good narration needs your own voice or cloud TTS.
- Local vision review is weaker than cloud models; review is advisory.
- Export speed depends on frame-capture throughput (Phase 0 will give real numbers).
- No Intel Mac support.

---

## 7. Performance targets (initial, to validate)
| Metric | Target |
|---|---|
| Idle with a project open | < 250 MB |
| Editing + live preview (1080p) | < 1 GB |
| Export peak, 1080p, no local LLM loaded | < 2 GB |
| Export of a 60 s 1080p30 motion video | ≤ 2–3 min on M-series (spike will confirm) |
| Background processes when idle | None besides WebKit's own content process |

---

## 8. Phased roadmap

Estimates assume one experienced developer working with AI assistance; adjust after Phase 0.

**Phase 0 — Technical spikes (1–2 weeks).** Go/no-go on the core bets.
- WKWebView seek + snapshot: fps at 1080p and 4K, transparency, font determinism.
- AVFoundation composition: footage + alpha overlay + captions + audio → HEVC/H.264.
- On-device transcription word timings: Apple Speech vs WhisperKit accuracy/speed.
- JSON reliability: one template schema filled by Claude, GPT, an NVIDIA-hosted model and a local Ollama model.
- Exit: written results, chosen renderer and transcriber, memory measurements.

**Phase 1 — Core engine & editor, no AI (4–6 weeks).**
Project package, scene model, style system, 5–6 templates, preview player, format presets, cached scene rendering, export with validation. *Usable to make a motion video by hand.*

**Phase 2 — Talking-head (3–4 weeks).**
Import + proxies, transcription, transcript/caption editor, caption styles, word-anchored overlays, face-aware reframe, hybrid sequence and split/PiP layouts.

**Phase 3 — AI layer (3–4 weeks).**
Provider adapters (Anthropic, OpenAI-compatible), keychain, per-task routing, prompt set from the skills, idea → script → storyboard → scenes, transcript → overlay suggestions, TTS integration, contact-sheet review with optional vision critique.

**Phase 4 — Creative depth & v1 polish (3–4 weeks).**
Whiteboard, isometric and remaining templates; performance pass with Instruments; crash/recovery testing; onboarding; signing + notarisation → **v1.0**.

**Phase 5+ — Post-v1.** In the order of §5.3.

Total to v1: roughly 14–20 weeks of focused work, contingent on Phase 0.

---

## 9. Open questions for review
See the conversation summary; decisions there will be folded into this document before implementation starts.
