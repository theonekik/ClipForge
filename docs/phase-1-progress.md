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
