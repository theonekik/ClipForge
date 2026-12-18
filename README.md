# ClipForge

A native macOS app for faceless, explainer and talking-head videos. Local-first, model-agnostic.

**Continuing development? Start with [HANDOFF.md](HANDOFF.md) and [AGENTS.md](AGENTS.md).**

- Architecture: [docs/architecture-proposal.md](docs/architecture-proposal.md)
- Phase 0 results: [docs/phase-0-results.md](docs/phase-0-results.md)
- Phase 1 progress: [docs/phase-1-progress.md](docs/phase-1-progress.md)

## Build and run the app

Needs Xcode 27 and macOS 26 or later.

```bash
scripts/build-app.sh          # builds build/ClipForge.app (release)
open build/ClipForge.app
```

The first launch creates `~/Movies/ClipForge/Untitled.clipforge` with a sample project. Add your Fish Audio key in ClipForge → Settings to use your Fish voices; it is stored in the Keychain.

## Command line

The same engine without the window, for scripted or headless use:

```bash
.build/debug/clipforge-cli sample  out/Demo.clipforge [--voice kik-voice]
.build/debug/clipforge-cli narrate out/Demo.clipforge
.build/debug/clipforge-cli stills  out/Demo.clipforge --aspect 9:16
.build/debug/clipforge-cli export  out/Demo.clipforge --aspect 9:16
```

## Layout

```
Sources/ClipForge/       the SwiftUI app
Sources/clipforge-cli/   command-line front end
Sources/ClipForgeCore/   project model, templates, renderer, narration, export, model client
Sources/spike-*/         Phase 0 experiments (throwaway)
Templates/runtime/       timeline.js, the seekable-template contract
Templates/<name>/        one template per folder: index.html + manifest.json
Support/                 Info.plists
scripts/build-app.sh     assembles and signs ClipForge.app
out/                     spike output (git-ignored)
```

## Running the spikes

Run from the repository root.

```bash
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)   # if the CLT SDK is broken
swift build
.build/debug/spike-render diagram-reveal 1080 hevc
.build/debug/spike-overlay out/presenter.mov out/diagram-reveal-1080-prores.mov
.build/debug/spike-speech out/narration.aiff
.build/debug/spike-llm
```

Templates can also be opened directly in a browser; without a host they loop on their own.

Reference material: [iart-ai/explainer-video-skills](https://github.com/iart-ai/explainer-video-skills) and [iart-ai/talking-head-skills](https://github.com/iart-ai/talking-head-skills) (MIT) — creative rules adapted, no code copied.
