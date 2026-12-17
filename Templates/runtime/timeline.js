// ClipForge template runtime.
//
// Contract every template follows (the reference skills' `?t=N` seek harness,
// made formal):
//   - parameters arrive as `window.__params` (injected by the host before load)
//   - the template builds ONE CF.Timeline and calls CF.ready(timeline)
//   - the host drives frames with `window.__seek(seconds)` and reads
//     `window.__duration`
//   - nothing reads the clock or Math.random(): the same t always draws the
//     same frame
//
// Tweens are applied in insertion order on every seek, so a later tween on the
// same property must start from the value the earlier one ends on.
(function () {
  const ease = {
    linear: (t) => t,
    outCubic: (t) => 1 - Math.pow(1 - t, 3),
    inOutCubic: (t) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2),
    outBack: (t) => {
      const c1 = 1.70158, c3 = c1 + 1;
      return 1 + c3 * Math.pow(t - 1, 3) + c1 * Math.pow(t - 1, 2);
    },
  };

  class Timeline {
    constructor() { this.tweens = []; this.duration = 0; }
    // apply(p) receives eased progress in [0, 1] (outBack may overshoot 1).
    add(start, dur, apply, easing = "outCubic") {
      this.tweens.push({ start, dur, apply, ease: ease[easing] || ease.outCubic });
      this.duration = Math.max(this.duration, start + dur);
      return this;
    }
    hold(until) { this.duration = Math.max(this.duration, until); return this; }
    seek(t) {
      for (const tw of this.tweens) {
        const k = tw.dur <= 0 ? (t >= tw.start ? 1 : 0)
                              : Math.min(1, Math.max(0, (t - tw.start) / tw.dur));
        tw.apply(tw.ease(k));
      }
    }
  }

  const lerp = (a, b, p) => a + (b - a) * p;

  window.CF = {
    Timeline, lerp, ease,
    params: window.__params || {},
    ready(tl) {
      window.__seek = (t) => { tl.seek(t); return document.body.offsetHeight; };
      window.__duration = tl.duration;
      tl.seek(0);
      if (!window.__hostDriven) {
        // Opened in a browser for preview: loop playback.
        const t0 = performance.now();
        const tick = (now) => {
          tl.seek(((now - t0) / 1000) % (tl.duration + 1));
          requestAnimationFrame(tick);
        };
        requestAnimationFrame(tick);
      }
      window.__ready = true;
    },
  };
})();
