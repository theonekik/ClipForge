# ClipForge motion design: adopting the iart-ai skills

How ClipForge adopts seven iart-ai skill packs (all MIT) to make excellent
explainers and talking-head videos. Written 2026-12-17.

## What each pack contributes

| Pack | What ClipForge takes |
|---|---|
| **b-roll-skills** (talking-head-b-roll) | The core of the talking-head redesign: three treatments per line (**Speaker**, **Overlay**, **Cover**), a face box that overlays avoid, per-beat timing (structure leads ~6 frames, facts land on their word, punchlines wait for their word), and rhythm rules (open and close on the speaker, no speaker-only stretch over ~8 s, covers 3–8 s, the speaker returns between covers). Light surfaces by default. |
| **motion-design-skills** (animation-principles, motion-art-direction, shot-composition) | A **motion language** per project: one personality (Premium, Corporate, Playful, Energetic) fixing one entrance ease, one exit ease, a base timing unit, stagger rhythm and overshoot budget. One hero per frame; restraint; holds after each beat. Easing and duration tables. |
| **kinetic-typography-skills** | Text reveals: line-mask rise (the default), word stagger, blur-in, clip wipe; stagger 60–100 ms per line, 40–70 ms per word; total reveal capped near 0.8 s. Static type first: tight tracking, 1.1–1.2 line height. |
| **motion-skills** (craft guide, motion catalog, animated-infographic, chart-animation, lower-thirds) | The **"not a slide deck"** standard: content in time, not space; one idea in focus, shown as something that changes; text supports the picture. A named move vocabulary (line-mask-reveal, counter-rollup, highlight-sweep, connector-draw, before-after-wipe, push/wipe/match-cut transitions). |
| **explainer-video-skills** | Already the basis of ClipForge's explainer skills: script → storyboard → scenes, frame-filling layout, platform safe zones, pacing. |
| **javascript-animation-skills** | Hand-drawn canvas techniques (ink line, marker fill, words-as-shape) for the whiteboard look later, and a QC habit: deterministic frames, layout checks, contact sheets. Its code-synthesised soundtrack is a later option. |
| **web-animation-skills** | Implementation hygiene: transform/opacity-first animation, SVG draw-on (stroke-dashoffset), reduced-motion thinking. GSAP itself is not bundled (see below). |

## The central decision: a recipe library, not model-written code

The packs assume a strong agent writes bespoke animation code for every video
and inspects its own renders. ClipForge must stay model-agnostic, including
local 7B models that can't do that reliably, and must render the same frame on
every seek.

So ClipForge carries the craft itself, as a library of **recipes**: each one a
deterministic, frame-pure animation built to the packs' rules (easing, stagger,
timing, layout, face avoidance). A model's job shrinks to what any model can
do: read the transcript or script, choose a treatment and recipe per line, and
fill it with the speaker's own words and numbers. Rules then validate and
repair the plan (rhythm, timing, collisions) before anything renders.

A strong model improves word choice and recipe choice; a weak model still gets
well-made motion. Model-written custom scenes for strong models can come
later, sandboxed, as an optional extra.

Not adopted: Remotion, Node, Playwright, GSAP, After Effects, Lottie, paid
TTS or image generation. ClipForge already renders with WebKit off-screen and
encodes natively; a small shared motion runtime replaces GSAP.

## Shared motion runtime (`Templates/runtime/motion.js`)

Used by every template, so all motion speaks one language:

- **Personalities** (from motion-art-direction):

  | Personality | Unit | Enter ease | Overshoot | Stagger |
  |---|---|---|---|---|
  | Premium | 0.5 s | (0.4, 0, 0.2, 1) | none | 80 ms |
  | Corporate (default) | 0.35 s | easeOutExpo (0.16, 1, 0.3, 1) | ≤3% | 60 ms |
  | Playful | 0.3 s | easeOutBack (0.34, 1.56, 0.64, 1) | 10–20% | 50 ms |
  | Energetic | 0.22 s | easeOutExpo, shorter | 15–30% | 40 ms |

  Exits always ease in, at about 0.7× the entrance duration.
- **Moves**: line-mask rise, word stagger, blur-in, clip wipe, scale-pop,
  counter-rollup, draw-on, highlight sweep; all pure functions of time.
- **Clocks**: a structure clock that leads by ~6 frames, and the audio clock for
  facts and reveals gated on a word.

## Talking head: three treatments

| Treatment | Picture | Used for | Recipes |
|---|---|---|---|
| **Speaker** | The recording alone | Opening, opinions, stories, the call to action, the close | n/a |
| **Overlay** | The speaker plus one small graphic away from the face | One concrete thing worth seeing while the speaker still matters | lower third, callout, stat card, checklist, keyword pop, punch-in zoom |
| **Cover** | A full-frame animated scene; the voice continues | Lines better shown than said: numbers, comparisons, processes, a key statement | **number**, **compare**, **steps**, **statement** |

- **Face box**: found on the Mac with Apple's Vision framework from sampled
  frames, mapped through the crop/fit framing into output coordinates.
  Overlays are placed above or below the face, whichever has more room; none
  may enter the box.
- **Timing**: each recipe's structure leads its word slightly; numbers settle
  on the word that says them; a statement's keywords reveal as they are said.
- **Rhythm rules** (enforced after planning): no cover in the first or last
  ~2.5 s; covers 3–8 s; at least ~2.5 s of speaker between covers; overlays
  never overlap a cover; speaker-only stretches over ~10 s are reported.
- **Captions** stay on over covers (most viewers watch muted).

Cover recipes, all light by default (paper and ink from the project style):

- **number**: one figure counts up and settles on its word; label below; an
  optional "from" value for context.
- **compare**: 2–3 bars grow, each settling on its spoken value; the largest
  is accented.
- **steps**: a process of 2–5 steps; nodes appear on their words and a
  connector draws between them.
- **statement**: one sentence set large; words rise by line mask as spoken,
  1–2 keywords highlighted.

## Explainers: from slides to shots (phase B)

- Word-anchored events: narration is already transcribed for word timings, so
  each scene's reveals land on the words that name them.
- New scene recipes that show change: growth chart (line draws, stops at
  each figure), compare bars, before/after wipe, a kinetic hook.
- Transitions from the motion language (cut, push, wipe, match) instead of
  page swaps; an ambient layer (slow gradient drift) on long holds.
- Retire the eyebrow label above titles; make title, big-number and end-card
  fill the frame.

## Phases

| Phase | Scope |
|---|---|
| **A** (done, Dec 2026) | Motion runtime and personalities; talking-head covers (4 recipes); face box; rhythm rules; planner teaches three treatments; app editing for covers and motion style. Tested on a real clip. |
| **B** | Explainer: word-anchored reveals, new recipes, transitions, fixed under-filled templates. |
| **C** | QC: text-off-frame and face-collision checks in review; per-scene contact sheet in the app. |
| **D** | Looks: hand-drawn ink and marker for whiteboard; optional synthesised soundtrack; optional model-written scenes for strong models. |
