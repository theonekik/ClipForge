# ClipForge handoff

Everything another coding agent (Codex, Antigravity, Claude Code, anyone) needs to continue ClipForge development. Last updated 2026-12-18 at **v0.6.5** (branch `faceless/redesign`).

Read this file, then [AGENTS.md](AGENTS.md) for the working rules. The rules are not optional: several of them exist because of bugs the owner hit.

---

## 1. What ClipForge is

A native macOS 26 app (Swift 6, SwiftUI, no Xcode project, Swift Package Manager only) that makes videos, mostly **faceless** YouTube videos and Shorts:

idea → script → voice → shots → designed pictures → export MP4 in 16:9 and 9:16 → thumbnails, carousels, Shorts.

It also does **talking-head** videos (your footage plus overlays, captions and cut styles) and quick **template explainers**.

Local-first: voice timing, drawing, captions, mixing and encoding run on the Mac. Only writing, shot design and frame review call AI models (the user's own providers: NVIDIA, OpenRouter, Gemini, Anthropic, local servers).

Owner: Kiran. The owner works by dropping feature requests and judging the result visually. Keep the app **visual, not text-heavy**, premium-looking, light on memory, and stable.

## 2. Build, run, install

Needs macOS 26+ and Xcode 27 command-line tools.

```bash
cd ClipForge
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
swift build                       # debug build: .build/debug/ClipForge and .build/debug/clipforge-cli
./scripts/dev-sign.sh             # ALWAYS after swift build, before running anything from .build (see rule K1)
swift test                        # 19 tests, all must pass
./scripts/build-app.sh            # release app bundle at build/ClipForge.app, signed
./scripts/regress.sh              # end-to-end regression (needs working model keys), see section 8
```

Install for the owner (they run `/Applications/ClipForge.app`, and it must be the **only** copy):

```bash
./scripts/build-app.sh
osascript -e 'tell application id "app.clipforge.ClipForge" to quit'
rm -rf /Applications/ClipForge.app && ditto build/ClipForge.app /Applications/ClipForge.app
SetFile -a E /Applications/ClipForge.app            # hide the .app extension in Finder
rm -rf build/ClipForge.app                          # never leave a second copy (Spotlight shows both)
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/ClipForge.app
open /Applications/ClipForge.app
```

If the running app refuses to quit (the owner may have a sheet open), do **not** force-kill it. Stage the bundle somewhere outside the project and install it when the process exits (see `install-when-quit` in section 9).

Versioning: bump `CFBundleShortVersionString` (three parts: 0.6.0) and `CFBundleVersion` (integer +1) in `Support/ClipForge-Info.plist` at each meaningful checkpoint. Tag it `vX.Y.Z` and push the tag. The owner will call a stable checkpoint 1.0.0.

## 3. Repository map

```
Package.swift              targets: ClipForgeCore (library), ClipForge (app), clipforge-cli, spike-* (old experiments), tests
Sources/ClipForgeCore/     the engine, no UI. Everything testable lives here.
Sources/ClipForge/         SwiftUI app
Sources/clipforge-cli/     command-line front end to the same engine (used for testing)
Tests/ClipForgeCoreTests/  Swift Testing (@Test) unit tests
Looks/                     built-in faceless looks (web pages: index.html + engine.js + look.json)
Templates/                 explainer templates (web pages) + runtime
Skills/                    built-in explainer "skills" (template sets)
Support/                   Info.plists and entitlements
scripts/                   build-app.sh, dev-sign.sh, regress.sh, make-dmg.sh
docs/                      architecture and phase notes (older, still accurate on fundamentals)
out/                       scratch test projects (git-ignored)
```

### Engine (ClipForgeCore), by area

| Area | Files | Notes |
|---|---|---|
| Project format | `Project.swift`, `ProjectPackage.swift`, `Faceless.swift` | A video is a `.clipforge` folder: `project.json`, `media/`, `cache/`, `exports/`, `usage.jsonl`. Old files must keep decoding: new fields are optional or have defaults in `init(from:)`. |
| Settings and keys | `Settings.swift`, `Secrets.swift` | `~/Library/Application Support/ClipForge/settings.json`. API keys live in ONE Keychain item (service `app.clipforge`, account `api-keys`, JSON dictionary), read once, lazily. |
| Signed-in apps | `AgentCLI.swift` | Claude Code (`claude -p`, models sonnet/opus/fable/haiku), Codex (`codex exec`, models from `~/.codex/models_cache.json`) and Antigravity (`agy -p`, `agy models`) as model providers: `ModelProfile.Kind.agent`, `baseURL` `agent://claude|codex|antigravity`. Text only (no images). `AppSettings.firstRun` routes tasks to the first installed one on a new Mac. Test with `CLIPFORGE_ALL_TASKS=claude-code`. |
| Shareable build | `Seeder.swift`, `scripts/make-dmg.sh`, `docs/friend-setup.html` | `make-dmg.sh` builds with `SEED=1`: styles, built looks and posters go in `Resources/Seed` (no .git, videos, logs, briefs), signed ad hoc so no personal certificate is inside. `Seeder` copies anything missing into Application Support once per build. `EdgeVoiceSetup` installs edge-tts with `/usr/bin/python3 -m pip install --user`. |
| Models | `ModelClient.swift`, `ModelChain.swift` | OpenAI-compatible and Anthropic APIs, model discovery (`availableModels`), vision detection. `ModelChain` = ask a task's model, then fast stand-ins on the same key, then other providers, with time limits and retries. |
| Script writing | `FacelessBuilder.swift` (`ScriptWriter`) | Word budget = minutes × speaking rate (Edge 152 wpm). Outline then chapters for long videos. `fit()` tightens or fills out, `tidy()` removes looped sentences and unfinished endings. `ScriptWriter.write(writers:)` falls back writer by writer. |
| Script shoot-out | `ScriptShootout.swift` | 3 models pitch (title, hook, chapter plan), score each other blind. Total = hook and content equal, capped at content + 1.5. 45 s limit per pitch, 40 s per judge. `alternates(of:)` finds other strong models on the same key. `retrying` and `limited` helpers live here. |
| Voice | `Narrator.swift`, `VoiceTrack.swift`, `VoiceCatalog.swift`, `FishAudioTTS.swift`, `Transcriber.swift` | Engines: Edge (default), Gemini TTS, Fish Audio, ElevenLabs, local OpenAI-style servers. Word timing from Apple speech recognition. The Apple system voice was removed on purpose. |
| Shots | `Faceless.swift` (`ShotPlanner`, `ShotFiller`), `ShotDesigner.swift` | Voice track cut into phrases, then the planning model designs each shot as JSON (batches of 18, 90 s limit, then hand-over). |
| Rendering | `TemplateRenderer.swift`, `FacelessExporter.swift`, `MovieWriter.swift`, `OverlayCompositor.swift`, `ExportPipeline.swift` | Off-screen WKWebView pages draw frames. Page contract: `window.__params`; page provides `READY`, `render(t)`, `DUR`, `EV`, `TEXTS(t)`. VideoToolbox H.264/HEVC. Several pages render ~15 s parts in parallel; unchanged parts are reused. |
| Sound | `AudioMixer.swift`, `MusicBed.swift`, `SoundDesigner.swift` | Code-made music beds and ~30 effects. Ducking, mastering to −14 LUFS. Sound design sets: Subtle, Cinematic, Punchy, plus beat grid. |
| Captions | `Captions.swift` | Styles drawn into frames. |
| Stills | `StillMaker.swift` | YouTube thumbnails (3 × 1280×720), Instagram carousel (6–8 × 1080×1350), moving "live" carousel (4 s looping MP4 slides, music carries across). |
| Shorts | `ShortsMaker.swift` | Best 25–58 s moments of a long video, re-cut for 9:16. |
| Talking head | `TalkingHead.swift`, `FaceLocator.swift` | Overlays, zooms, cut styles (calm, punchy, documentary, still), pause cutting. |
| Studio | `Studio.swift`, `StyleLibrary.swift`, `StylePosters.swift` | 120+ styles from six public skill repos (downloaded to `~/Library/Application Support/ClipForge/Studio/sources`) plus imported skill zips. **Studio builds a new look by running the `claude` CLI** (Claude Code) on the style's SKILL.md. See section 6. |
| Review | `FrameReviewer.swift` | Vision model checks rendered frames. |
| Housekeeping | `Cleanup.swift`, `UsageLog.swift`, `MemoryProbe.swift` | Free Up Space; per-video AI usage (`usage.jsonl`); memory reporting. |

### App (Sources/ClipForge)

- `ClipForgeApp.swift`: menus (File, View, Video), app delegate.
- `AppModel.swift`: the one `@Observable` model: open project, pages (`home`, `video`, `styles`), activity jobs, debug env hooks.
- `ContentView.swift`: side rail plus page. `SideRail.swift`: rail and Styles page. `HomeView.swift`: start screen.
- `NewVideoView.swift`: New Video sheet, faceless form, shoot-out `PitchBoard`.
- `FacelessModel.swift` / `FacelessWorkspace.swift`: faceless stages Script → Voice → Pictures → Review → Deliver.
- `LooksSheet.swift`: the look and style gallery (import, remove, previews).
- `SettingsView.swift`, `VoicePicker.swift`: providers, model pickers, voices.
- `Theme.swift`: the design system (ember palette, `.primary`, `.primaryLarge`, `.soft`, `.card` button styles). Use it, don't invent new colours.

## 4. Data locations on the owner's Mac

- Videos: `~/Movies/ClipForge/*.clipforge`
- Settings: `~/Library/Application Support/ClipForge/settings.json`
- Built looks: `~/Library/Application Support/ClipForge/Looks/`
- Studio sources, posters, imported styles: `~/Library/Application Support/ClipForge/Studio/`
- Global AI usage log: `~/Library/Application Support/ClipForge/usage.jsonl`
- Keys: Keychain item `app.clipforge` / `api-keys`. **Never read it with `security find-generic-password`** (that triggers a prompt for the owner).

## 5. Current state (v0.5.1)

Working and regression-tested on 2026-12-18:

- New Video: idea or own script, Write Directly or **Pitch Scripts** (shoot-out, top pitch shown to confirm, others one click away), lengths 45 s to 12 min that land on time (45 s → 45.9 s, 5 min → 814/825 words) with a proper ending.
- Faceless pipeline in both shapes; 2-minute video exports in ~25 s (16:9) and ~19 s (9:16); −14 LUFS.
- Styles page with previews for every style, shape badges, **New Video in This Style**, Import Style Skill (any zip or folder with SKILL.md), Remove from Gallery.
- Thumbnails, still and moving carousels, Make Shorts, sound design, talking-head cut styles and pause cutting.
- Model and voice discovery per provider, with previews.
- Start screen, side rail with the open video as a tile, AI usage per video, Free Up Space.
- Every page opens at 36–77 MB with no crash; no Keychain prompt at launch.

Known issues and notes:

- The owner's NVIDIA model is `stepfun-ai/step-5-preview`: slow, reasoning-heavy, ignores "thinking off". The fallback chain handles it (Qwen4 on the same key takes over). Recommend Qwen4 or Kimi as the NVIDIA model.
- The owner's OpenRouter key returns 401 "User not found" (needs re-entering by the owner).
- Gemini Flash returns 503 under load; retries and hand-over handle it.
- Talking-head import bug (0.6.4): with a slow planning model (NVIDIA step-5) on a 1 min+ clip, `suggestBeats` hit the 180 s request timeout, the whole import was deleted and the error alert was hidden behind the New Video sheet, so the sheet just came back. Now: 150 s limit then built-in rules, 4000 max tokens, and the sheet closes on error. Verified with a 124 s clip.
- Some steps still use a single model with no fallback: `ExplainerGenerator` (template explainers), `TalkingHead.suggestBeats` (now time-limited with rule fallback, but no second model), `StylePosters`, `FrameReviewer`. Moving them to `ModelChain` is a good small task.
- The ready look "Clean motion" has no poster image.
- If a shot-design batch fails on every model, those shots keep their rule-based filler design. The video still renders; the user can press Redesign.

## 6. Studio style builders (0.6.1)

`StudioBuilder.swift` decides who builds a new Studio look, in this order: the builder chosen in **Settings → Models → "Builds new styles"** (plus "Style builder model"), then Claude Code, Antigravity, Codex, then API models (planning/writing task models first, then every other ready non-local provider, e.g. NVIDIA `stepfun-ai/step-5-preview`). If one fails (not installed, out of plan, signed out, error), the next takes over; the job detail shows who is working. Settings fields: `studioBuilder` (model profile id), `studioBuilderModel` (optional).

- Agents (`Studio.round`): Claude Code `claude -p … --output-format stream-json --permission-mode acceptEdits`; Antigravity `agy -p … --mode accept-edits --output-format stream-json --settings <allow-list JSON>` (its headless mode blocks most shell, so the style folder is copied into `style/` and removed after); Codex `codex exec --sandbox workspace-write --skip-git-repo-check -C <dir>`. The owner's Codex plan is out until 2027-01-13.
- API models (`Studio.apiRound`): brief, style guide and reference look are inlined in one prompt; the model answers with `=== FILE: name === … === END ===` blocks (or `=== COPY: engine.js ===`), parsed by `Studio.parseFiles`. 900 s limit, 32k tokens.
- The checks (render both shapes, near-empty-frame check, poster) are unchanged and builder-neutral.
- Test hooks: `CLIPFORGE_STUDIO_BUILDER=antigravity[@model]` picks the builder; `CLIPFORGE_STUDIO_ONLY=1` tries only that one. CLI: `studio-builders` (prints the order), `studio-look … [--model m]`, `studio-improve`.

**Test result 2026-12-18:** order verified with `studio-builders`. A real Chalkboard build with NVIDIA `stepfun-ai/step-5-preview` alone hit the 900 s limit ("took too long"): step-5 is too slow to write a whole look in one reply; in normal use the next builder takes over. Recommend Qwen4/Kimi on NVIDIA as the API builder, or Antigravity. **Still to verify:** build one Studio look with each builder (Chalkboard was the planned test style): Claude Code, Antigravity, NVIDIA step-5 API; the Settings picker lists the agents and their models; the Looks sheet footnote and "X builds the look" text show the right builder; `swift test`; then install, tag v0.6.1 and push.

### New icon and DMG (0.6.1)

App icon redrawn from the owner's reference ("Glossy ClipForge Studio Icon"): artwork only (no text) on deep violet, in `Support/AppIcon.icon/Assets/artwork.png`; `swift scripts/make-icon.swift <reference.png> <out.png>` recreates it. `make-dmg.sh` now leaves out unfinished looks (no `poster.png`). `build/ClipForge-0.6.5.dmg` (every style package + finished looks) made on 2026-12-18 and copied to `~/Desktop` (replaces older ones). Rebuild with `./scripts/make-dmg.sh`. Installed in /Applications.

### 1-minute default (0.6.1)

New videos default to 1 minute (`FacelessRequest.minutes`, `ChannelPreset.minutes`, CLI `--minutes` defaults). A saved channel preset still at 9 minutes is moved to 1 once (`AppSettings.defaultsVersion` = 1), so a later deliberate 9 is kept.

## 7a. Interface restyle to the owner's reference (DONE in 0.6.2, with rename to "ClipForge Studio")

Shipped: Theme.swift palette + `StudioBackdrop` + `.panel()`; labelled sidebar (Home, Projects page = HomeView(allProjects:), Styles, Templates/Create open New Video, AI status pill, Settings); new Home. Appearance setting key is now `appearance.studio`, default Dark. Bundle name/display name "ClipForge Studio"; bundle file stays /Applications/ClipForge.app and bundle id unchanged (Keychain trust). Inner pages use `.studioSurface()` (backdrop, see-through lists and forms) and `StudioSplit` instead of NavigationSplitView; checked: Home, faceless Pictures stage, Styles, Settings. Not yet checked: light mode, other stages, New Video and Looks sheets, talking-head and explainer workspaces.

Original plan:

Reference images: [docs/design/reference-dashboard.png](docs/design/reference-dashboard.png) (whole-app look) and [docs/design/reference-icon.png](docs/design/reference-icon.png) (icon, already done in 0.6.1). The owner asked on 2026-12-18 how feasible it is; the answer was "very doable, a few hours, two steps". **Before starting, get the owner's answers to the open questions below.**

Open questions for the owner:
1. Rename the app to **"ClipForge Studio"** (window title, Home header, menus, `CFBundleName`/`CFBundleDisplayName`)? Keep the bundle id `app.clipforge.ClipForge` either way (Keychain trust and settings depend on it).
2. Go ahead with both steps?

### Step 1: theme across the whole app
- `Theme.swift`: new palette. Background deep violet/near-black indigo (≈ #120826 → #0B0618), panels slightly lighter violet (≈ #1C1035) with 1 px violet-tinted borders, accent gradient orange → magenta → violet (≈ #FF8A1F → #E040C8 → #7B3BFF, as in the icon ring), amber #FFB020 for highlights, green for "Ready"/"Rendered". Keep `.primary` (now the orange-violet gradient with glow on hover), `.soft`, `.card` names so callers don't change; selected rail item = warm orange-brown fill (see Home in the mockup).
- Window background: soft orange/violet diagonal glow in the top-right of the content area (as in the mockup header), drawn once (a gradient, not an image) to keep memory low.
- Side rail (`SideRail.swift`, `ContentView.swift`): labelled rail like the mockup: Home, Projects, Styles, Templates, divider, + Create; bottom: status pill ("Ready · Local + Cloud": green dot when a model and voice are set up, amber when something needs attention; click opens Settings → Models) and Settings. The open video stays as a tile in the rail.
- Dark appearance is the default (`.preferredColorScheme(.dark)` unless the user picks otherwise); keep a light variant usable (AGENTS.md: light and dark).
- Apply to the faceless workspace, sheets and Settings via the shared styles only; don't restyle view by view.

### Step 2: new Home (`HomeView.swift`)
- Header: app icon (the artwork) + "ClipForge **Studio**" (white + orange) + one-line tagline in violet ("Create explainer, talking head and animated videos — fast and easy").
- "Start a New Video": 5 cards with an icon, title and one line; hover lifts, first card highlighted orange. Map to what exists: Explainer/Faceless video (New Video sheet, faceless), Talking Head (talking-head flow), Whiteboard (New Video with the studio-whiteboard look), Diagram Animation and Data Story (New Video with a matching explainer template or style preset). No new engines.
- "Quick Start": a row of 4 cards using **real style posters/previews** (`StylePosters`, built looks' `poster.png`) with a duration badge (0:45, 1:00…); click = New Video in This Style with that length. "View All Templates →" opens the Styles page.
- "Recent Projects": list rows with thumbnail (`ProjectPicture`), title, kind · shape (16:9 / 9:16), relative time, badge (Draft grey / Rendered green when an export exists), ••• menu (Open, Show in Finder, Move to Trash via the existing `TrashButton` logic); "Open Project…" button on the right.
- Differences from the mockup on purpose: no account/avatar button (ClipForge has no accounts); Quick Start shows real previews, not illustrations; cards map to existing video kinds.

### Checks for this work
AGENTS.md rules apply: build, dev-sign, `swift test`, screenshot Home, Styles, a faceless video (each stage), Settings, in dark and light; memory at rest still ≈40–80 MB; no Keychain prompt. Then bump to 0.7.0, tag, push, install, and send the owner screenshots.

### 7b. Next: inner pages from the owner's second reference ([docs/design/reference-inner-pages.png](docs/design/reference-inner-pages.png))

Approved direction (2026-12-18), not done yet unless marked:
- **Styles page** (top left): palette icon + title, orange "New Video in This Style", search with filter button, orange selected category chip, "Popular Styles" grid with a check badge on the chosen card. (DONE in 0.6.3.)
- **Settings** (bottom right): DONE in 0.6.3: header + icon tab bar (General, Channel, Voices, Models; custom, replaces TabView). Still to do: Export and Storage tabs, and (General, Channel, Voices, Models, Export, Storage) with the selected tab in an orange box; Models tab as two panels: "Model Connections" list (status dot, provider, chevron, + Add Provider) and "Task Assignments" (icon, task, model menu) with an info note.
- **Templates page** (bottom left): its own page (rail "Templates" opens it instead of New Video): search, category chips (Explainer, Talking Head, List & Tips, Comparison, Data Story, How-To, Finance), cards with picture, duration badge, name and "16:9 · N scenes". Back it with the explainer Skills plus faceless presets.
- **Video editor** (top right): top bar (home, title menu, Saved, Preview, orange Render…), Scenes list with thumbnails and time ranges, player with 16:9 menu, right panel tabs Scene/Graphics/Text/Audio (Shot, Duration, Framing segmented, Mood, Motion, Captions and Background Music toggles), and a multi-track timeline (Video, Graphics, Captions, Music waveform) with a playhead. Biggest piece: map onto FacelessWorkspace's existing stages without losing Script/Voice/Review/Deliver.

## 7. Roadmap (owner-approved, not built yet)

In the owner's priority order:

1. **Vlog hook** (from the owner's "vlog-edits" skill pack, analysed, not installed): 10–25 s beat-cut intro from footage plus a song. Beat grid (`SoundDesigner.BeatGrid`), cuts on beats, white silhouette flashes (Vision person segmentation), picture-in-picture windows, typed title, big gold place name.
2. **Talking-head extras** (from "NextPhase Editor V2"): huge captions behind the speaker (Vision segmentation mask), a picture-montage hook, an end title the speaker stands in front of.
3. **AI correction chat** in the editor: the user types a direction after a render; the planning model edits only the affected shots (via `ShotDesigner.design(only:)`), re-renders them, and shows progress in the chat.
4. **One-click YouTube publish**: OAuth (the owner signs in), the AI writes title, description, tags, picks a playlist, sets thumbnail and Shorts flag; quick review, then Publish. Instagram later.
5. Move the remaining single-model steps to `ModelChain` (section 5).
6. ~~Studio agent abstraction~~ done in 0.6.1 (section 6), needs its test pass.
7. A future DMG must **bundle the essential style skills** (not download them on first use).

Skipped on purpose: Editor V3 (needs paid Higgsfield credits), ACE-Step original music (15 GB download).

## 8. How to check your work (the owner's standing rule)

**Design rule:** every visual change must look right in both light and dark mode (see AGENTS.md, Design). Light mode: soft lavender page, white panels, violet accents; dark: deep violet. Both checked for Home and Styles in 0.6.3.


> "You should still check for the overall app stability when implementing or removing anything."

After every change:

1. `swift build`, `./scripts/dev-sign.sh`, `swift test` (all pass).
2. Launch the debug app on the page you touched and take a screenshot (env hooks below). Check memory with `footprint <pid>` (rest ~40–80 MB, an open 5-minute video ~165–210 MB).
3. For pipeline changes, run `./scripts/regress.sh` (writes, builds and exports a 45 s Short and checks its length; thumbnails; carousel).
4. Confirm no Keychain prompt appeared (`pgrep -fl SecurityAgent` is empty).
5. Commit, push, and at checkpoints bump the version and tag.

Debug env hooks for the app (`.build/debug/ClipForge`):
- `CLIPFORGE_OPEN=/path/to/video.clipforge` opens a video
- `CLIPFORGE_STAGE=script|voice|pictures|review|deliver` picks the stage
- `CLIPFORGE_PAGE=styles` opens the Styles page
- `CLIPFORGE_NEW_IN=<style id>` opens New Video with that style chosen

Useful CLI commands (`.build/debug/clipforge-cli`):
```
models | engines | voices <engine> | list-models <provider> [--all]
write <project> "<idea>" --minutes 2
shootout "<idea>" --minutes 2 [--write]
faceless <project> <script.txt> --formats 16:9,9:16 [--look id]
design <project> [--shots 1,2,3] [--batch-seconds 90]
export <project> --aspect 16:9|9:16
thumbnails <project> | carousel <project> [--live]
cuts <project> calm|punchy|documentary|still [--tighten]
studio-styles | import-style <zip or folder> | style-previews | cleanup
```

## 9. Snippets

Screenshot a debug window without stealing focus (needs the window id):

```bash
.build/debug/ClipForge & P=$!; sleep 9
W=$(swift -e 'import CoreGraphics; let pid = Int32(CommandLine.arguments[1])!; for w in CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]] where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0 { print(w[kCGWindowNumber as String]!); break }' $P)
screencapture -x -o -l$W shot.png; footprint $P | grep Footprint; kill $P
```

Install when the owner quits the app:

```bash
while pgrep -f "/Applications/ClipForge.app/Contents/MacOS/ClipForge" >/dev/null; do sleep 5; done
rm -rf /Applications/ClipForge.app && ditto "$NEW_APP" /Applications/ClipForge.app && SetFile -a E /Applications/ClipForge.app && open /Applications/ClipForge.app
```

## 10. Version history

| Version | What |
|---|---|
| 0.6.5 | Version shown under Settings in the sidebar; Templates and Create hidden from the sidebar for now; styles without a preview hidden; talking-head graphics: chosen model 90 s, then 2 faster models on the same key, then rules, reported as a fading notice (`AppModel.notice`) instead of an alert |
| 0.6.4 | Talking-head import of 1 min+ clips fixed: graphics planning has a 150 s limit and falls back to built-in rules instead of failing; import errors close the sheet so the message shows |
| 0.6.3 | Styles page and Settings tab bar to the inner-pages reference |
| 0.6.2 | ClipForge Studio restyle (violet theme, sidebar, new Home), renamed |
| 0.6.1 | Studio builder fallback chain and picker; 1-minute default length |
| 0.6.0 | Signed-in Claude Code, Codex and Antigravity as providers (no API key); shareable .dmg with every style and built look; Set Up Free Voice; new Macs use a signed-in app automatically |
| 0.5.1 | Regression fixes: slow or busy models no longer stall writing, shot design, thumbnails or carousels; 45 s Shorts land on length; a pasted `# Title` isn't narrated |
| 0.5.0 | Live carousel; scripts fit the chosen length with a proper ending; faster shoot-out (limits, streaming, top pitch to confirm, hook and content equal); writer fallback; New Video in This Style |
| 0.4.1 | Open video as a tile in the rail; sound design kit (Subtle, Cinematic, Punchy) |
| 0.4.0 | Talking-head cut styles and pause cutting; previews for every style; tidier menus; carousel and thumbnails in the Video menu |
| 0.3.0 | Ember palette and responsive buttons; ElevenLabs; local voice server check; thumbnails and carousel |
| 0.2.0 | Script shoot-out; shape badges on styles |
| earlier | Faceless pipeline, Studio, looks gallery, model and voice discovery, single Keychain item, start screen, cleanup (see `git log`) |
