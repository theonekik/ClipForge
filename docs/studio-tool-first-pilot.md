# Studio tool-first pilot (2026-12-19)

Scope: Whiteboard, Chalkboard and Marker on Paper only. These are original
ClipForge board layouts based on their existing style categories, not exact
reproductions of upstream demos. Other Studio styles still use the existing
builder until the pilot is verified.

- `PreparedStudioLook` copies the bundled renderer and a typed recipe. No
  skill installation or coding model is needed. Both aspect ratios must pass
  Studio's checks before the look appears in the ready catalog.
- A selected planning model can return small semantic JSON: headline, layout,
  items, icon and exact number. A missing/failing model falls back to local
  text/number/icon layouts, with an 8-second limit per batch and a 30-second total limit on the prepared design
  batch. A new prepared-style video skips the throwaway default-look design.
- The renderer exposes a stable frame key after its short entrance animation so
  the existing native exporter can reuse identical frames.
- No new runtime dependency. Existing projects and look manifests still decode.

Validation on the restricted remote session:
- Swift build and offline regression (unit tests) passed with isolated SwiftPM
  caches. A separate native Canvas raster pass rendered 48 frames, covering
  both formats and all three recipes, including long text and multiple layouts.
- The optional WebKit integration test could not start its child processes:
  sandbox extensions were denied. The native export, real small local model,
  app appearance/memory, signing, installation and full regression remain
  unverified. Do not mark this pilot stable or ship it until those pass.

On the Mac with its normal signing identity, run:

```sh
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
swift build
./scripts/dev-sign.sh
CLIPFORGE_RENDER_TEST=1 swift test
./scripts/regress.sh
```

Then create a 30–60 second video for each pilot style with the owner's normal
online provider and with a basic keyless local provider. Compare preparation
and whole-video times separately, inspect both aspect ratios and verify memory
and both UI appearances. No paid voice tests: use Edge or cached narration.

## Native follow-up, December 2026

Signed debug build, native WebKit checks and both Styles appearances passed.
Styles footprint was 78 MB light and 76 MB dark. No SecurityAgent observed.
The owner’s installed app was left running. No installation or commit.

Using the cached Edge cat narration in out/reg-45s.clipforge (18 shots),
all three boards rendered at 1920×1080 and 1080×1920. FFmpeg decoded the
six no-model and six Qwen2.5 0.5B Q4_K_M exports. Video was 45.87 s and
audio 45.85 s. Timings are single runs with other tests active, in seconds.

| Style | WebKit preparation (first pass) | No planner wide / tall | Qwen planning | Qwen wide / tall |
| --- | ---: | ---: | ---: | ---: |
| Whiteboard | 1.20 | 11.18 / 12.24 | 2.21 | 9.51 / 10.59 |
| Chalkboard | 0.32 | 9.31 / 6.78 | 1.24 | 7.33 / 6.78 |
| Marker on Paper | 0.31 | 6.77 / 6.73 | 0.94 | 6.73 / 6.76 |

Keyless OpenAI-compatible planners choose icons. Local text and number
extraction keep prompt metadata off the board. Qwen returned usable entries
for 17, 0 and 15 shots respectively. The renderer covered all remaining shots.
The original online regression spoke a writing prompt and failed at 19.07 s.
A new writer check rejects these known echoes. Recheck with a responsive
provider before shipping. The online planner timed out on all three boards.

To rerun the opt-in benchmark, copy the three preview folders printed by
preparedBoardsRenderBothShapes into an isolated directory beside a copy of
the sample project with its media. Set BOARD_SAMPLE to the absolute package
path and run swift test --filter benchmarkBoards. For local planning also
set BOARD_LOCAL to the model served on localhost port 18343. The CLI accepts
CLIPFORGE_LOCAL_MODEL and CLIPFORGE_LOCAL_PORT for temporary local routing.

Final local regression passed with zero failures. Qwen wrote the script
in 1 s. Edge and project build took 102 s including a retry. Both outputs
were 41.13 s. Voice, Pictures, Review and Deliver measured 100, 99, 99
and 137 MB with the project open. Investigate sustained memory before release.
Online retry used local fallback after 8.18–8.57 s and all six MP4s decoded.
The online full regression was stopped after its duration failures. No
successful online planning comparison yet. Temporary Qwen weights removed.

## 0.6.6 validation

The full local regression passed with Qwen 2.5 0.5B and Edge narration.
The 45-second request produced 43.17-second exports in both formats.
Thumbnail and carousel pictures were generated from the film and narration
without a planning model. Native WebKit tests passed for the three board
styles in both shapes. The test project used 105 MB on Deliver, while home
used 55 MB. An online model successfully planned one shot, but the tested
online providers timed out on larger groups. Prepared boards use local layouts
when the planner cannot respond. Other Studio styles still require their
existing builder, and the wider style library has not been converted.
