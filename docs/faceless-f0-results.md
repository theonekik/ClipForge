# Faceless F0 spike results (17 December 2026)

Plan: https://claude.ai/artifact/JEEsnELztu7NTQLFFHHKWB. Mac mini M4, 16 GB. All renders through ClipForge's own off-screen WKWebView renderer.

## Pages from other contracts

`TemplateRenderer.load(page:servedFrom:)` serves a folder at `cfpage://page/…` (a `WKURLSchemeHandler`), so pages that use absolute paths (`/core/lib.js`) and ES modules load; `file://` refuses both. Lemo-Opuscar's contract (`READY`, `render(t)`, `DUR`, `EV`, `TEXTS(t)`) is mapped onto ClipForge's (`__ready`, `__seek`, `__duration`), so Lemo pages render unmodified.

| Page | Kind | Size | Speed | Peak memory (app / WebKit) | Re-seek |
|---|---|---|---|---|---|
| Lemo `stick-explainer` | Canvas 2D | 1920×1080 | 139 fps, 4.6× realtime | 62 / 220 MB | identical |
| Lemo `brick-toy` | three.js PBR, depth of field | 1920×1080 | 9.8 fps, 0.33× realtime | 55 / 410 MB | identical |
| Lemo `brick-toy` | same | 1080×1920 | 9.7 fps, 0.32× realtime | 59 / 688 MB | identical |
| ClipForge `spike-toon` | three.js toon, outlines | 1080×1920 | 138 fps, 4.6× realtime | 61 / 111 MB | identical |
| ClipForge `spike-toon` | same | 1920×1080 | 143 fps, 4.8× realtime | 61 / 107 MB | identical |

Findings:
- WebGL works in the off-screen view; a toon look renders far faster than realtime in both shapes, so the Quick Story reel look is viable.
- Heavy PBR Studio looks run at about a third of realtime: a 10-minute film takes about 30 minutes to render. Fine for Studio, shown as a background job.
- Lemo demo pages are hard-wired to 1920×1080 (at 9:16 the picture fills only the top). Studio briefs must require layout from `innerWidth × innerHeight`, as Lemo's TECHNIQUE.md already asks.
- Lemo pages need their fonts (`fonts/`, not in git) and asset packs (`tools/fetch.sh hdri`); Studio setup must fetch them.

## One voice track

`VoiceTrackBuilder` narrates a script one paragraph at a time (cached), joins the clips with 0.45 s gaps into one AAC track, transcribes it on this Mac (SpeechAnalyzer) and aligns the transcript to the script's own words (Needleman–Wunsch on normalised tokens; unmatched words share their neighbours' time by length).

Test: 4 paragraphs, 122 words, Fish `kik_voice`: 45.9 s of audio built in 10.5 s. 87% of words matched directly; the rest were numbers written as words ("nineteen sixty seven", which the transcriber writes as digits), timed by interpolation inside the right span. The first word of each paragraph lands 0.09–0.14 s before the measured join point (the transcriber's onsets run slightly early), within the 0.1–0.15 s a cut needs.
