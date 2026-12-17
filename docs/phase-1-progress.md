# Phase 1 progress: core engine and editor

Status on 17 December 2026: first working slice done. Explainers can be built, narrated and exported end to end, in the app or from the command line.

## What works

| Area | Status |
|---|---|
| Project | `.clipforge` folder: `project.json` (sorted, atomic writes), `media/`, `cache/scenes/`, `exports/`. Autosaves 0.4 s after an edit. Reopens the last project. |
| Templates | 4, each with a `manifest.json` that drives the inspector: Title, Process diagram, Big number, End card. All respect the safe area and size text to fit the frame. |
| Formats | 16:9, 9:16, 1:1, 4:5, switchable at any time. Safe-area guides in the preview. |
| Preview | Live looping web view laid out at export size and zoomed to fit, so the preview matches the render. |
| Narration | Per scene, from the script. Apple's system voice (free, offline) or any trained Fish Audio voice (kik-voice tested). Marked stale when the script or voice changes. Unused audio is pruned. |
| Export | Scene length = longest of the template, narration + 1 s, and the minimum. Each scene renders once to an HEVC clip cached by a hash of template, params, format and length; the clips and narration are joined into an H.264/AAC MP4. |
| App | Scene list (add, delete, reorder), preview, inspector, toolbar (format, voice, narrate, export with progress and cancel), menus and shortcuts, Settings for the Fish key (Keychain). |
| Packaging | `scripts/build-app.sh` builds a 1.5 MB `ClipForge.app` signed with the Apple Development identity. |

## Measured

| Check | Result |
|---|---|
| App at idle, project open | 19 MB |
| Fish narration, 4 scenes (15.5 s of audio) | 7.2 s |
| Export 22 s at 1080p, cold cache | 6.6 s, 25 MB app memory |
| Same export, warm cache | 3.3 s |
| Export at 9:16, cold cache | 6.4 s |
| Export from inside the app, 9:16 (scene cache warm) | 78 MB peak |

## Fixed on the way

- `Scene` clashed with SwiftUI's `Scene`; the project type is now `VideoScene`.
- Template element ids like `name` and `top` shadow `window` properties in WebKit; templates now look elements up explicitly.
- On the first app launch, scene 4's template was overwritten with scene 3's. It didn't reproduce, but it matches a known SwiftUI behaviour where a reused picker writes its old value. The inspector is now rebuilt per scene and binds by scene id instead of list position.

## Not yet done in Phase 1

- Narration loudness normalisation (Fish audio peaks at −0.6 dB).
- Timing graphics to words in the narration. The word timings exist (Phase 0 spike 3) but aren't wired into templates yet.
- Undo/redo, duplicate scene, drag-and-drop media.
- More templates (whiteboard, comparison, quote, lower third).
- Scene-cache size limit and cleanup.
- An app icon; Developer ID signing and notarization (needs a Developer ID certificate).

## Speech engines and models (added 17 December 2026)

Voices and models are configured in Settings and saved to `~/Library/Application Support/ClipForge/settings.json`, which the app and `clipforge-cli` share. Keys go to the Keychain (one entry per engine or model), with an environment variable as fallback.

**Speech engines.** A project's voice is an engine plus a voice. Five wire formats cover any provider:

| Kind | Covers | Key |
|---|---|---|
| Apple | macOS `say`, offline | none |
| Edge | Microsoft's Read Aloud voices, through the open-source `edge-tts` tool | none |
| Gemini | Gemini TTS, Interactions API (`gemini-3.8-flash-tts`) | yes |
| OpenAI-compatible | any `POST /audio/speech` server: OpenAI, Kokoro-FastAPI, LocalAI, Voice Studio | optional |
| Fish Audio | including cloned voices such as kik-voice | yes |

If the project's voice fails, ClipForge tries the fallback list in order (default: Edge → Gemini → Apple). The narration records which engine actually spoke and why, and the app marks fallback scenes.

Edge has no official API, so ClipForge calls `edge-tts` rather than re-implementing Microsoft's token scheme, which now changes with Edge releases. If Microsoft changes it again, `pipx upgrade edge-tts` is the fix.

**Models.** Profiles use either the Anthropic Messages API or the OpenAI-compatible API, and can be marked as accepting images. Each task (script writing, scene planning, vision review) is routed to its own profile. Presets: local Qwen2.5-VL on llama.cpp, Ollama, LM Studio, Nemotron 3.5 Super VL (NVIDIA, and free through OpenRouter), Gemini Flash, Claude Sonnet, OpenAI.

**Vision review.** The first vision feature is the skills' frame QA. Each scene's settled frame is rendered, scaled to 768 px and checked against the layout rules (cut-off text, platform UI zones, frame fill, readability, one idea per frame).

| Test | Result |
|---|---|
| Fish kik-voice, Gemini Puck, Edge Andrew | all narrate; Edge 2–13 s per scene, Gemini ~3.5 s, Fish ~1.7 s |
| Fallback (Fish voice that doesn't exist) | Edge took over, with the reason recorded |
| Edge MP3 narration through export | works |
| Review, local Qwen2.5-VL 7B | ~5 s per frame (34 s unscaled); passed every 9:16 frame |
| Review, Gemini 3.5 Flash-Lite | ~1.2 s per frame; flagged three 9:16 frames as under-filled, correctly |
| Review, Nemotron VL on OpenRouter | not run: OpenRouter rejects the configured key ("User not found") |
| Gemini 3.8 Flash | HTTP 503 "high demand" during testing |

The 7B local model is too lenient as a critic. A stronger vision model should be routed to review when quality matters.

## Skills and talking head in the app

**New Video (⌘N, or the toolbar button).** A gallery of skills, each with its
icon, summary and rules. Ready: Explainer, Talking head, Diagram animation,
Whiteboard, Data story. Coming soon: Isometric, Repo launch.

- *Explainer-type skills:* type an idea (or paste a script), pick length and
  format, then **Create Video**. The writing model drafts the script, the
  planning model picks a template per beat from that skill's set, and the new
  project opens in `~/Movies/ClipForge`. **Start Blank** makes an empty project
  in the skill's style. Tested in the app with local Qwen2.5-VL 7B: "How a heat
  pump moves heat" → 7 scenes in ~45 s. The 7B model's choices are weak (two
  "big number" scenes with no number); a larger model plans better.
- *Talking head:* choose a video, your name and format, then **Import and
  Transcribe**. ClipForge copies the video into the project, transcribes it on
  this Mac, and the planning model (or built-in rules) suggests graphics.

**Talking-head workspace.** Left: captions style and the graphics list
(lower third, callout, stat), **Suggest Graphics**, **Add at Playhead**.
Middle: the footage cropped to the output format with captions and graphics
live on top; play/scrub. Right: edit the selected graphic (text, start,
duration, "Set to Playhead"), caption style and position, and the transcript
(click a line to jump). Export composites everything into an MP4 (12.5 s clip
→ 5.7 s, 66 MB peak).

**Previews now use the export renderer.** WebKit's page zoom, used to fit the
live preview into the window, makes `innerWidth` the export size but leaves
`vw/vh/vmin` measuring the small on-screen view, so template text came out
~2.4× too small. Scaling the web view by bounds or a layer transform didn't
work either. Previews now show frames from the off-screen `TemplateRenderer`
(the same one exports use), driven by the app's clock: pixel-identical to the
export, and they keep playing when WebKit would pause page animations.
App memory with a preview playing: ~190 MB.

**Template fixes from testing:** whiteboard strokes (underline and bullets were
dashed because of `non-scaling-stroke`), whiteboard now fills the frame, and
diagram labels share one size and stay inside the frame.

## First real footage test (iPhone, 89 s, portrait HEVC + spatial audio)

| Step | Result |
|---|---|
| Import + on-device transcription | 155 words in 1.6 s; 3 mishearings ("train" for "drain") |
| Graphics plan, local Qwen2.5-VL 7B | 18 s |
| Export 9:16 | 36 s (2.5× realtime), 30 MB peak; rotation, sync and stereo track correct |
| Export 16:9 (overlay cached) | 12.5 s, 89 MB peak |

Fixed from this test:
- **Framing.** Portrait footage in a 16:9 frame was cropped to eyes and nose.
  New `framing` setting (Automatic / Fill / Fit with blurred background);
  Automatic fits when footage and output orientations differ. The live player
  matches (blurred backdrop layer).
- **Nameless lower third** ("unknown") no longer appears; a lower third needs a
  speaker name. Placeholder roles are dropped.
- **Stat cards for spoken figures** are added even when the model misses them
  ("15% missing"); "100%" is skipped; callouts that are just a number are dropped.
  Graphics stay up at least 2.5 s.
- **Transcript correction**: a pencil on each transcript line; same word count
  keeps timings, otherwise the line's time is shared by word length. Captions
  update immediately.

Still weak: the 7B model's callout wording (single words like "settings").
A larger planning model is the fix, not more prompt rules.

## New talking-head graphics

| Kind | What it does | Where |
|---|---|---|
| Checklist | Items tick in as each is said ("First… Second… Finally") | Top, wraps long items |
| Keyword pop | One big phrase with an optional emoji for a section's main idea | Above the head |
| Punch-in zoom | Footage scales 110–125% toward the face (cut in 0.12 s, ease out 0.2 s) | Compositor + player |
| Callout emoji | Optional emoji before callout text | Callout pill |

- Zooms are applied to the footage in `OverlayCompositor` (shared `ZoomCurve`)
  and to the player layers in the app; they're excluded from the overlay, so
  editing a zoom doesn't re-render the cached graphics layer. Zooms may overlap
  other graphics; they keep 3 s apart from each other.
- Rule fallbacks: a checklist from enumeration words, zooms on questions, stat
  cards for figures. They fill in what the model misses.
- Model graphics are snapped to their words (models see sentence starts only):
  a stat to its number, a callout or keyword to its first matching word.
- Emoji the model puts inside text are moved to the emoji field.

Same clip, three planners (all with the rule fallbacks):

| Planner | Time | Result |
|---|---|---|
| Local Qwen 7B | 15 s | 8: single-word callouts, checklist, 1 zoom, 1 keyword |
| Gemini 3.5 Flash-Lite | 4 s | 11: 5 zooms, emoji callouts, keyword, stat, checklist |
| Nemotron Super VL (NVIDIA) | 11–152 s | 10: good callouts, no emoji or zooms of its own |

Nemotron is a reasoning model: ClipForge now sends
`chat_template_kwargs.enable_thinking=false` to it by default (it otherwise
spent the whole reply budget thinking and returned nothing).

## Vision review with Nemotron Super VL

Tested on a 4-scene project at 9:16 and 16:9 against frames checked by eye
(9:16 truth: title, "7×" and end card under-filled; timeline fine).

- Nemotron answers in ~1–3 s per frame with thinking off.
- **Both Nemotron and Gemini were inconsistent on "does it fill the frame"**:
  between two runs Nemotron flipped two verdicts; Gemini flagged the one frame
  that was fine and passed two that weren't.
- **Fill is now measured, not judged.** `FrameReviewer.coverage` finds the
  bounding box of everything that differs from the background (corner colour)
  and flags frames under 30% coverage. The measurement is also given to the
  model, which then judges only clipping, safe zones, readability and clutter.
  With this, both models match the ground truth on all 8 frames.
- Replies were being cut off (600-token cap → 1500) and failing to parse when a
  model omitted an issue field (fields now default).

## App icon, dark mode and design review

- **Icon:** `Support/AppIcon.icon` (Icon Composer format: a white play triangle
  struck by a spark, on the brand red-orange). `actool` compiles it in
  `build-app.sh` into `Assets.car` with macOS 26's default, dark, clear and
  tinted variants, plus an `.icns` fallback. Preview: `docs/images/app-icon.png`.
- **Accent colour:** `Support/Assets.xcassets/AccentColor` (#C63E27 light,
  #EC6A4A dark), set as the app's accent, so selection, focus rings and
  default buttons match the icon and templates instead of the system blue.
- **Dark mode:** all UI uses semantic colours; Settings → General adds an
  Appearance choice (System, Light, Dark). Video previews and exports are
  unaffected.

Design review against [impeccable](https://github.com/pbakaus/impeccable)
(Operate mode: a tool should disappear into the task; native controls;
restrained colour; accent for selection and state only):

- Already in line: native SwiftUI controls throughout, SF Symbols only,
  semantic colours, standard sidebar / preview / inspector layout.
- Fixed: every scene row said "needs narration" in orange; state is now
  plain secondary text, with orange kept for real problems (fallback voice,
  failed review).
- Fixed: the skill gallery was a grid of identical icon + heading + text
  cards; each card now shows a real rendered frame of that skill's look.
- Fixed: Suggest Graphics replaced every graphic, edits included, with no
  warning; it now asks first when graphics exist.
- Fixed: off-screen renderers left their hidden window open after release.
- Still to do (templates, not the app): the title, big-number and end-card
  templates leave most of the frame empty, and the title template's kicker
  above the headline is a pattern impeccable rejects outright.


## Motion design, phase A: talking-head covers (Dec 2026)

Adopted from the iart motion, b-roll, kinetic-typography and animation skill
packs; the design is in [motion-design.md](motion-design.md).

- Shared motion runtime (`Templates/runtime/motion.js`) with four styles
  (Premium, Clean, Playful, Energetic), chosen per project in the inspector.
- Cover scenes: full-frame scenes while the voice continues. Layouts:
  one number (counts up and settles on its word), comparison bars, steps
  joined by a drawn line, and a statement revealed word by word as spoken,
  with highlighted words. Each grows to fill the frame. Captions turn to plain
  ink over a cover.
- Face box from Apple Vision (median of 8 frames) at import, on open for
  older projects, and in `clipforge-cli suggest`. Overlays go above or below
  the face; on a close-up they may cover the hairline, never the eyes, and
  shrink no further than 80%.
- Rhythm rules: no cover in the first or last 2.5 s, covers 3 to 8 s, at
  least 2.5 s of speaker between covers, nothing else during a cover. Clashes
  are won by the more informative graphic (checklist, stat, lower third,
  keyword, callout), not the earlier one.
- Planner: the prompt describes the three treatments and cover layouts, and
  asks for one cover per 25 to 40 s. Without a model, or when the model plans
  none, the first spoken figure becomes a number cover. Repeated growing
  checklists from a model are merged.
- App: cover editor (layout, title, value, items with reveal times,
  statement text and highlights), Add at Playhead offers covers.
- Tested on the iPhone clip (89 s, 9:16): stills of all four layouts and a
  full export, 35 s at 150 MB peak. Gemini Flash-Lite planned a statement
  cover on its own; Nemotron planned none (the rule-based cover filled in)
  and took 22 to 486 s per run on NVIDIA's hosted service.
- Fixed while testing: the overlay failed to load ("Script error") because
  covers were built before their helpers were declared.
- Not yet: phase B (explainer upgrades), C (QC checks for text off frame and
  face collisions) and D (looks, soundtrack). The step fields in the cover
  editor are narrow.
