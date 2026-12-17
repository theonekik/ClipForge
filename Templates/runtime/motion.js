// ClipForge motion language: one personality per project, so every move in a
// video comes from the same hand (motion-art-direction, animation-principles
// and kinetic-typography in the iart-ai skill packs, MIT).
//
// Everything here is a pure function of time: the same t gives the same frame.
(function () {
  const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
  // Cubic-bezier easing (x1, y1, x2, y2), solved for x by Newton steps.
  function bezier(x1, y1, x2, y2) {
    const cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx;
    const cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by;
    const x = (u) => ((ax * u + bx) * u + cx) * u, y = (u) => ((ay * u + by) * u + cy) * u;
    const dx = (u) => (3 * ax * u + 2 * bx) * u + cx;
    return (t) => {
      t = clamp(t);
      if (t === 0 || t === 1) return t;
      let u = t;
      for (let i = 0; i < 8; i++) { const d = dx(u); if (Math.abs(d) < 1e-6) break; u -= (x(u) - t) / d; }
      return y(clamp(u));
    };
  }
  const curves = {
    outExpo: bezier(0.16, 1, 0.3, 1),       // entrances: arrive with energy, settle softly
    outQuint: bezier(0.22, 1, 0.36, 1),
    premium: bezier(0.4, 0, 0.2, 1),
    outBack: bezier(0.34, 1.56, 0.64, 1),   // overshoot and settle
    inExpo: bezier(0.7, 0, 0.84, 0),        // exits: accelerate away
    inCubic: bezier(0.32, 0, 0.67, 0),
    inOut: bezier(0.65, 0, 0.35, 1),        // moves that stay on screen
  };

  // Personality presets: unit = base duration in seconds; everything else is
  // a multiple of it. Exits take ~0.7 of an entrance and always ease in.
  const presets = {
    premium:   { unit: 0.5,  enter: curves.premium, pop: curves.premium, exit: curves.inCubic, stagger: 0.08, travel: 0.03, overshoot: 0 },
    corporate: { unit: 0.35, enter: curves.outExpo, pop: curves.outQuint, exit: curves.inExpo, stagger: 0.06, travel: 0.04, overshoot: 0.03 },
    playful:   { unit: 0.3,  enter: curves.outExpo, pop: curves.outBack, exit: curves.inExpo, stagger: 0.05, travel: 0.05, overshoot: 0.15 },
    energetic: { unit: 0.22, enter: curves.outExpo, pop: curves.outBack, exit: curves.inExpo, stagger: 0.04, travel: 0.06, overshoot: 0.25 },
  };

  function language(name) {
    const m = Object.assign({}, presets[name] || presets.corporate);
    // Progress of a move starting at `start`, lasting `len` units (default 1).
    m.in = (t, start, len = 1, curve = m.enter) => curve((t - start) / (m.unit * len));
    m.out = (t, end, len = 0.7, curve = m.exit) => 1 - curve((t - (end - m.unit * len)) / (m.unit * len));
    // Show 0..1..0 over [s, e] with the personality's entrance and exit.
    m.envelope = (t, s, e) => (t < s || t >= e) ? 0 : Math.min(m.in(t, s), m.out(t, e));
    // A counter that is settled (readable) exactly on `at`, rolling over `len` seconds before it.
    m.count = (t, at, len = 0.9) => curves.outQuint((t - (at - len)) / len);
    return m;
  }

  // Line-mask rise: the element's wrapper clips; the child rises from below its
  // baseline. Call once on build; returns a setter taking progress 0..1.
  function maskRise(el) {
    const wrap = document.createElement("span");
    wrap.style.cssText = "display:inline-block;overflow:hidden;vertical-align:bottom;padding-bottom:.08em;margin-bottom:-.08em";
    el.parentNode.insertBefore(wrap, el); wrap.appendChild(el);
    el.style.display = "inline-block";
    return (k) => { el.style.transform = `translateY(${(1 - k) * 110}%)`; };
  }

  window.CFMotion = { clamp, bezier, curves, presets, language, maskRise };
})();
