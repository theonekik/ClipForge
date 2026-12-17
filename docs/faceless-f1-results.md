# Faceless F1: engine results

Measured on Apple M4, 16 GB, debug build, 17 Dec 2026.

| Test | Look | Voice | Length | Both shapes exported in | Loudness | True peak |
|---|---|---|---|---|---|---|
| Six degrees Short | Toon town (film, three.js) | Fish kik_voice | 47 s, 26 shots | 35 s | −14.0 LUFS | −1.6 dBFS |
| Sleep long-form, 12 chapters | Clean motion (templates) | Edge | 8 min 54 s, 122 shots | 10 min 11 s | −14.0 LUFS | −0.9 dBFS → ceiling lowered to −2 dBFS before AAC |

Peak app memory 35–63 MB; peak resident memory 800 MB on the long video (audio mixed in memory as 48 kHz float).

## What changed to make long videos hold up

- A voice track keeps one voice throughout: it retries the chosen voice (3 s, 10 s, 30 s) instead of switching engines mid-video. Edge rate-limited this test once and the retry carried it.
- Narration clips are reused for unchanged text and voice, so re-recording after an edit only pays for the changed paragraphs. A broken or empty clip is deleted, never reused.
- Composition: the audio track is added after the captions track, or its automatic track ID takes the captions' ID and the compositor fails (−17390).
- The captions layer reports a frame key; frames with the same key reuse the last image instead of a new snapshot.

## Known gaps (next phases)

- Pictures don't yet illustrate the narration: the stand-in filler puts the shot's own words on screen, which repeats the captions. The planning model (F4) and the Quick looks (F3) replace it.
- No hook treatment, music library or emphasis moves yet.
