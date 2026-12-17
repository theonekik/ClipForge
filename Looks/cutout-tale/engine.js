// GrowKaz cutout engine, ported from pycairo (playlikemen/roblox-reels-skill,
// skills/growkaz-cutout-tales/scripts/engine.py) to Canvas through cairo.js.
// Flat-vector puppet characters, layered sets and pop-in overlays, all drawn
// in code at 1920×1080 design units. Deterministic: no clock, no Math.random.
"use strict";
(function () {
  const PI = Math.PI, TAU = 6.3;
  const LINE = [0.17, 0.11, 0.09, 1];
  const DW = 1920, DH = 1080;   // design frame of every set

  const hexc = (h, a = 1) => { h = h.replace("#", ""); return [parseInt(h.slice(0, 2), 16) / 255, parseInt(h.slice(2, 4), 16) / 255, parseInt(h.slice(4, 6), 16) / 255, a]; };
  const clamp = (x, a = 0, b = 1) => Math.max(a, Math.min(b, x));
  const ease = (t) => { t = clamp(t); return t * t * (3 - 2 * t); };
  const back_out = (t) => { t = clamp(t); const c = 2.2; return 1 + (c + 1) * (t - 1) ** 3 + c * (t - 1) ** 2; };
  const lerp = (a, b, t) => a + (b - a) * t;
  const S = (s) => Math.max(s, 0.001);
  // Seeded generator (mulberry32), so layouts are the same every render.
  function rng(seed) { return () => { seed |= 0; seed = seed + 0x6D2B79F5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; }; }

  function rrect(c, x, y, w, h, r) {
    r = Math.min(r, w / 2, h / 2); c.new_sub_path();
    c.arc(x + w - r, y + r, r, -PI / 2, 0); c.arc(x + w - r, y + h - r, r, 0, PI / 2);
    c.arc(x + r, y + h - r, r, PI / 2, PI); c.arc(x + r, y + r, r, PI, 3 * PI / 2); c.close_path();
  }
  function poly(c, pts) { c.move_to(pts[0][0], pts[0][1]); for (const p of pts.slice(1)) c.line_to(p[0], p[1]); c.close_path(); }
  function stroke(c, w = 3.2, col = LINE) { c.set_source_rgb(col[0], col[1], col[2]); c.set_line_width(w); c.stroke(); }
  function fs(c, col, lw = 3.2) { c.set_source_rgba(col[0], col[1], col[2], col[3] ?? 1); c.fill_preserve(); stroke(c, lw); }
  function shade(c, pathFn, shadowFn, base, dark, lw = 3.2) {
    pathFn(); c.set_source_rgba(base[0], base[1], base[2], base[3] ?? 1); c.fill_preserve();
    c.save(); c.clip(); shadowFn(); c.set_source_rgba(dark[0], dark[1], dark[2], dark[3] ?? 1); c.fill(); c.restore();
    pathFn(); stroke(c, lw);
  }
  const darker = (col, k = 0.78) => [col[0] * k, col[1] * k, col[2] * k, col.length > 3 ? col[3] : 1];
  function font(c, size, bold = true) { c.select_font_face("Poppins", 0, bold ? 1 : 0); c.set_font_size(size); }
  function text_c(c, txt, x, y, size, col = LINE, bold = true) {
    font(c, size, bold); const e = c.text_extents(txt);
    c.move_to(x - e.x_advance / 2, y); c.set_source_rgba(col[0], col[1], col[2], col[3] ?? 1); c.show_text(txt);
  }
  function wrap(c, txt, size, maxw, bold = true) {
    font(c, size, bold); const lines = []; let cur = "";
    for (const w of txt.split(/\s+/).filter(Boolean)) {
      const t = (cur + " " + w).trim();
      if (c.text_extents(t).x_advance > maxw && cur) { lines.push(cur); cur = w; } else cur = t;
    }
    if (cur) lines.push(cur);
    return lines.length ? lines : [""];
  }

  // ======================= CHARACTERS =======================
  const SKINS = { a: hexc("e8b894"), b: hexc("c98d68"), c: hexc("8d5a3b"), d: hexc("f1cdb0"), e: hexc("6b4430") };
  const CAST = {
    you: { skin: "b", hair: "short", hair_col: hexc("2b1f1a"), shirt: hexc("e9e2d2"), jacket: hexc("3f6f8f"), pants: hexc("3a3f4c"), shoes: hexc("2d2a2a"), stubble: true },
    mom: { skin: "b", hair: "bun", hair_col: hexc("3a2a22"), shirt: hexc("b65a4a"), dress: true, pants: hexc("6a3a34"), shoes: hexc("3b2a26"), female: true },
    dad: { skin: "b", hair: "short", hair_col: hexc("4a4a4a"), shirt: hexc("7a8f6a"), pants: hexc("4a4038"), shoes: hexc("3b2a26"), mustache: true, stubble: true },
    boss: { skin: "d", hair: "slick", hair_col: hexc("1e1a1a"), shirt: hexc("f2efe8"), jacket: hexc("2a2a36"), tie: hexc("a8322c"), pants: hexc("2a2a36"), shoes: hexc("1a1616"), mustache: true },
    rich: { skin: "d", hair: "bald", hair_col: hexc("9a9a9a"), shirt: hexc("f2efe8"), jacket: hexc("3a2050"), tie: hexc("d8b45a"), pants: hexc("3a2050"), shoes: hexc("1a1616"), mustache: true, tophat: true, chubby: true },
    hero: { skin: "c", hair: "short", hair_col: hexc("1e1715"), shirt: hexc("c9a46a"), pants: hexc("5a4a3a"), shoes: hexc("4a3426"), patched: true },
    friend1: { skin: "a", hair: "curly", hair_col: hexc("7a3e22"), shirt: hexc("d9a23e"), pants: hexc("3a4a5c"), shoes: hexc("f0f0f0") },
    friend2: { skin: "c", hair: "long", hair_col: hexc("1e1715"), shirt: hexc("6a8fb8"), dress: false, pants: hexc("2e2e3a"), shoes: hexc("2d2a2a"), female: true },
    boone: { skin: "b", hair: "short", hair_col: hexc("2b1f1a"), shirt: hexc("8f6a4a"), jacket: hexc("3a2a2a"), pants: hexc("4a3a30"), shoes: hexc("3b2a1e"), mustache: true, stubble: true, stetson: hexc("2a1f1b"), bandana: hexc("a8322c"), holster: true },
    ruth: { skin: "a", hair: "long", hair_col: hexc("8a3a22"), shirt: hexc("e2d6bc"), jacket: hexc("6a4a2c"), pants: hexc("5a4a3a"), shoes: hexc("3b2a1e"), female: true, stetson: hexc("8a6a4a"), band: hexc("3a2a22"), holster: true },
    pip: { skin: "d", hair: "curly", hair_col: hexc("c89a4a"), shirt: hexc("6a8fb8"), pants: hexc("8a7a5a"), shoes: hexc("6a4a2a"), bandana: hexc("d8b45a") },
    sheriff: { skin: "c", hair: "short", hair_col: hexc("d0d0d0"), shirt: hexc("e8e0cc"), jacket: hexc("5a5a3a"), pants: hexc("3a3a40"), shoes: hexc("2a2220"), mustache: true, stetson: hexc("d8c8a0"), band: hexc("6a4a2a"), holster: true, star: true },
    kid: { skin: "b", hair: "short", hair_col: hexc("2b1f1a"), shirt: hexc("e8c34a"), pants: hexc("3a5a8a"), shoes: hexc("d84a3a"), chibi: true },
    worker: { skin: "b", hair: "short", hair_col: hexc("3a2a22"), shirt: hexc("4a6a9a"), pants: hexc("3a3a44"), shoes: hexc("2d2a2a"), mustache: true, stubble: true, cap: hexc("c9a23a") },
    scientist: { skin: "d", hair: "short", hair_col: hexc("8a8a8a"), shirt: hexc("f4f4f0"), jacket: hexc("f4f4f0"), pants: hexc("3a3f4c"), shoes: hexc("2d2a2a"), glasses: true },
    doctor: { skin: "c", hair: "bun", hair_col: hexc("1e1715"), shirt: hexc("7ab0b8"), jacket: hexc("f4f4f0"), pants: hexc("7ab0b8"), shoes: hexc("f0f0f0"), female: true, glasses: true },
    student: { skin: "a", hair: "long", hair_col: hexc("5a3a22"), shirt: hexc("e05a5a"), pants: hexc("3a4a6c"), shoes: hexc("f0f0f0"), female: true },
    elder: { skin: "b", hair: "bald", hair_col: hexc("d8d8d8"), shirt: hexc("8a6a9a"), jacket: hexc("5a4a3a"), pants: hexc("4a4038"), shoes: hexc("3b2a26"), mustache: true, glasses: true },
  };
  const POSES = {
    idle: { ba1: 0.12, ba2: -0.12, fa1: -0.12, fa2: 0.12 },
    hips: { ba1: 0.38, ba2: -1.25, fa1: -0.38, fa2: 1.25 },
    cross: { ba1: -0.25, ba2: -1.75, fa1: 0.25, fa2: 1.75, both_front: true },
    point: { ba1: 0.12, ba2: -0.12, fa1: -1.75, fa2: 0.15 },
    shrug: { ba1: 0.9, ba2: -1.7, fa1: -0.9, fa2: 1.7 },
    think: { ba1: -0.25, ba2: -1.75, fa1: -0.35, fa2: 2.75, both_front: true },
    wave: { ba1: 0.12, ba2: -0.12, fa1: -2.6, fa2: 0.35 },
    up: { ba1: 2.6, ba2: -0.35, fa1: -2.6, fa2: 0.35 },
    sad: { ba1: 0.05, ba2: -0.05, fa1: -0.05, fa2: 0.05 },
    hold: { ba1: 0.12, ba2: -0.12, fa1: -0.55, fa2: 1.6 },
    present: { ba1: 0.12, ba2: -0.12, fa1: -1.2, fa2: -0.3 },
  };
  const EXPR = {
    neutral: { brow: 0, smile: 0, look: 0 },
    happy: { brow: -3, smile: 6, look: 0 },
    worried: { brow: -6, smile: -4, look: 0, tilt: 1 },
    angry: { brow: 6, smile: -3, look: 0 },
    sly: { brow: 4, smile: 5, look: 2 },
    think: { brow: -4, smile: -1, look: 3 },
    sad: { brow: -7, smile: -6, look: -1 },
    shock: { brow: -9, smile: 0, look: 0, mouth_o: true },
  };

  function arm(c, sx, sy, a1, a2, col, dcol, skin, ua = 88, fa = 80, w = 26) {
    c.save(); c.translate(sx, sy); c.rotate(a1);
    shade(c, () => rrect(c, -w / 2, -6, w, ua + 8, w / 2), () => c.rectangle(w * 0.15, -10, w, ua + 30), col, dcol);
    c.translate(0, ua - 4); c.rotate(a2);
    shade(c, () => rrect(c, -w / 2 + 1, -6, w - 2, fa, w / 2 - 1), () => c.rectangle(w * 0.12, -10, w, fa + 20), col, dcol);
    c.new_sub_path(); c.arc(0, fa + 4, 13.5, 0, TAU); fs(c, skin);
    c.restore();
  }

  function head(c, d, t, ex, blink, chibi) {
    const skin = SKINS[d.skin], sd = darker(skin, 0.84), hc = d.hair_col;
    if (d.hair === "long") { rrect(c, -46, -48, 92, 120, 40); fs(c, hc); }
    if (d.hair === "bun") { c.new_sub_path(); c.arc(0, -62, 22, 0, TAU); fs(c, hc); }
    for (const s of [-1, 1]) { c.save(); c.translate(s * 38, 4); c.scale(0.6, 1); c.new_sub_path(); c.arc(0, 0, 13, 0, TAU); c.restore(); fs(c, skin); }
    let face;
    if (chibi) face = () => { c.new_sub_path(); c.arc(0, 0, 50, 0, TAU); };
    else if (d.female) face = () => { c.move_to(-37, -30); c.curve_to(-40, 10, -32, 36, -12, 50); c.curve_to(-4, 55, 4, 55, 12, 50); c.curve_to(32, 36, 40, 10, 37, -30); c.curve_to(30, -62, -30, -62, -37, -30); c.close_path(); };
    else face = () => { c.move_to(-38, -30); c.curve_to(-42, 10, -36, 34, -16, 52); c.curve_to(-6, 60, 6, 60, 16, 52); c.curve_to(36, 34, 42, 10, 38, -30); c.curve_to(30, -62, -30, -62, -38, -30); c.close_path(); };
    shade(c, face, () => { c.move_to(14, -70); c.curve_to(30, 0, 30, 30, 8, 70); c.line_to(60, 70); c.line_to(60, -70); c.close_path(); }, skin, sd);
    if (d.stubble) {
      c.save(); face(); c.clip();
      c.move_to(-40, 12); c.curve_to(-30, 30, -20, 40, 0, 42); c.curve_to(20, 40, 30, 30, 40, 12);
      c.line_to(40, 70); c.line_to(-40, 70); c.close_path(); c.set_source_rgba(0.2, 0.14, 0.11, 0.35); c.fill(); c.restore();
    }
    if (d.mustache) { c.move_to(-20, 26); c.curve_to(-10, 18, 10, 18, 20, 26); c.set_source_rgba(...hc); c.set_line_width(7); c.stroke(); }
    if (!chibi) { poly(c, [[2, -6], [10, 14], [-2, 16]]); c.set_source_rgba(...sd); c.fill(); }
    for (const s of [-1, 1]) {
      const ex_ = s * 16;
      if (blink) { c.move_to(ex_ - 8, -6); c.line_to(ex_ + 8, -6); stroke(c, 3); }
      else if (chibi) { c.new_sub_path(); c.arc(ex_ + (ex.look || 0), -4, 5, 0, TAU); c.set_source_rgb(...LINE); c.fill(); }
      else {
        c.save(); c.translate(ex_, -6); c.scale(1.4, 1); c.new_sub_path(); c.arc(0, 0, 5.5, 0, TAU); c.restore(); c.set_source_rgb(0.98, 0.95, 0.9); c.fill();
        c.new_sub_path(); c.arc(ex_ + 1.5 + (ex.look || 0), -6, 3.6, 0, TAU); c.set_source_rgb(...LINE); c.fill();
        if (d.female) { c.move_to(ex_ - 9, -10); c.line_to(s > 0 ? ex_ + 9 : ex_ + 8, -11); stroke(c, 2.6); }
      }
      const b = ex.brow || 0, inner = b > 0 ? b : b * 0.4, outer = b > 0 ? 0 : b, by = -21;
      const x_in = ex_ - s * 11, x_out = ex_ + s * 12;
      c.move_to(x_out, by + outer * 0.6); c.line_to(x_in, by + inner * 0.6 + (b > 0 ? 2 : b < 0 ? -2 : 0));
      c.set_source_rgba(...hc); c.set_line_width(d.female || chibi ? 5 : 7); c.stroke();
    }
    if (d.glasses) { for (const s of [-1, 1]) { c.new_sub_path(); c.arc(s * 16, -6, 11, 0, TAU); } c.move_to(-5, -6); c.line_to(5, -6); stroke(c, 2.6); }
    const sm = ex.smile || 0;
    if (ex.mouth_o) { c.save(); c.translate(0, 36); c.scale(0.8, 1); c.new_sub_path(); c.arc(0, 0, 7, 0, TAU); c.restore(); c.set_source_rgb(0.35, 0.12, 0.1); c.fill(); }
    else { c.move_to(-10, 35); c.curve_to(-4, 35 + sm, 4, 35 + sm, 10, 35); stroke(c, 3); }
    const hs = d.hair;
    if (["short", "curly", "slick", "long", "bun"].includes(hs)) {
      c.new_path();
      if (hs === "curly") {
        for (let i = 0; i < 9; i++) { const a = PI + i * PI / 8; c.new_sub_path(); c.arc(42 * Math.cos(a), -22 + 38 * Math.sin(a), 15, 0, TAU); }
        c.set_source_rgba(...hc); c.fill_preserve(); stroke(c, 2.5);
      } else {
        const top = () => {
          c.move_to(-41, -14); c.curve_to(-46, -64, 46, -72, 41, -14);
          if (hs !== "long" && hs !== "bun") c.curve_to(30, hs !== "slick" ? -36 : -40, -10, -44, -36, -26);
          else c.curve_to(20, -46, -20, -46, -41, -14);
          c.close_path();
        };
        shade(c, top, () => c.rectangle(14, -80, 40, 80), hc, darker(hc, 0.75), 2.8);
      }
    } else if (hs === "bald") {
      c.move_to(-38, -18); c.curve_to(-40, -6, -40, 4, -38, 10); c.set_source_rgba(...hc); c.set_line_width(8); c.stroke_preserve();
      c.move_to(38, -18); c.curve_to(40, -6, 40, 4, 38, 10); c.stroke();
    }
    if (d.cap) {
      shade(c, () => { c.move_to(-42, -24); c.curve_to(-44, -72, 44, -72, 42, -24); c.close_path(); }, () => c.rectangle(14, -80, 40, 60), d.cap, darker(d.cap));
      poly(c, [[-44, -24], [66, -24], [60, -14], [-44, -16]]); fs(c, darker(d.cap, 0.8));
    }
    if (d.stetson) {
      const hc2 = d.stetson;
      c.save(); c.translate(0, -38);
      shade(c, () => { c.move_to(-34, 0); c.curve_to(-36, -40, -26, -62, 0, -54); c.curve_to(26, -62, 36, -40, 34, 0); c.close_path(); }, () => c.rectangle(10, -80, 40, 90), hc2, darker(hc2, 0.75));
      c.move_to(-34, -12); c.line_to(34, -12); c.set_source_rgba(...(d.band || hexc("8a6a4a"))); c.set_line_width(8); c.stroke();
      shade(c, () => { c.move_to(-86, -2); c.curve_to(-60, 12, 60, 12, 86, -2); c.curve_to(92, 8, 70, 16, 0, 18); c.curve_to(-70, 16, -92, 8, -86, -2); c.close_path(); }, () => c.rectangle(-100, 10, 200, 20), hc2, darker(hc2, 0.75));
      c.restore();
    }
    if (d.tophat) {
      c.save(); c.translate(0, -40); c.rotate(-0.08);
      rrect(c, -64, -6, 128, 14, 6); fs(c, hexc("1c1a22"));
      rrect(c, -38, -82, 76, 80, 6); fs(c, hexc("1c1a22"));
      c.rectangle(-38, -22, 76, 12); c.set_source_rgba(...hexc("a8322c")); c.fill(); c.restore();
    }
  }

  function character(c, name, t, pose = "idle", expr = "neutral", blink = false, flip = false, pose2 = null, k = 0, seed = 0, silhouette = false) {
    const d = silhouette ? silhouetteOf(CAST[name] || CAST.you) : (CAST[name] || CAST.you);
    const p = Object.assign({}, POSES[pose] || POSES.idle);
    if (pose2 && POSES[pose2]) {
      const q = POSES[pose2];
      for (const key of ["ba1", "ba2", "fa1", "fa2"]) p[key] = lerp(p[key], q[key], k);
      if (k > 0.5) p.both_front = !!q.both_front;
    }
    const ex = (typeof expr === "object") ? expr : (EXPR[expr] || EXPR.neutral);
    c.save();
    if (flip) c.scale(-1, 1);
    const chibi = d.chibi;
    if (chibi) c.scale(0.62, 0.62);
    const ph = seed * 1.7, breathe = Math.sin(t * 2.1 + ph) * 0.012, bob = Math.sin(t * 2.1 + 0.6 + ph) * 1.6;
    const skin = SKINS[d.skin] || d.skinCol, wid = d.chubby ? 1.25 : 1.0, legh = chibi ? 150 : 230;
    for (const lx of [-24, 24]) {
      shade(c, () => { c.move_to(lx - 22 * wid, -legh); c.line_to(lx + 22 * wid, -legh); c.line_to(lx + 19, -26); c.line_to(lx - 19, -26); c.close_path(); },
        () => c.rectangle(lx + 6, -legh - 10, 34, legh), d.pants, darker(d.pants));
      rrect(c, lx - 22 + (lx > 0 ? 0 : -8), -30, 46, 30, 12); fs(c, d.shoes);
    }
    c.save(); c.translate(0, -legh + 2); c.scale(1 + breathe, 1 + breathe); c.translate(0, bob * 0.3);
    const shirt = d.shirt, jacket = d.jacket, sleeve = jacket || shirt;
    if (!p.both_front) arm(c, -52 * wid, -150, p.ba1, p.ba2, sleeve, darker(sleeve), skin);
    const tw = 56 * wid;
    const body = () => { c.move_to(-tw, -168); c.curve_to(-tw - 4, -100, -tw + 6, -40, -tw + 10, 6); c.line_to(tw - 10, 6); c.curve_to(tw - 6, -40, tw + 4, -100, tw, -168); c.curve_to(30, -182, -30, -182, -tw, -168); c.close_path(); };
    if (d.dress) shade(c, () => { c.move_to(-tw, -168); c.curve_to(-tw - 4, -100, -tw + 6, -40, -tw - 24, 120); c.line_to(tw + 24, 120); c.curve_to(tw - 6, -40, tw + 4, -100, tw, -168); c.curve_to(30, -182, -30, -182, -tw, -168); c.close_path(); }, () => c.rectangle(18, -200, 90, 340), shirt, darker(shirt));
    else shade(c, body, () => c.rectangle(18, -200, 90, 230), shirt, darker(shirt));
    if (d.patched) { rrect(c, -34, -70, 24, 22, 3); fs(c, hexc("8a6a44"), 2.4); }
    if (d.tie) { poly(c, [[-8, -168], [8, -168], [12, -60], [0, -44], [-12, -60]]); fs(c, d.tie, 2.6); }
    if (jacket) {
      shade(c, () => { c.move_to(-tw - 2, -166); c.curve_to(-tw - 6, -100, -tw + 4, -40, -tw + 8, 10); c.line_to(-14, 10); c.line_to(-16, -70); c.line_to(-26, -170); c.close_path(); }, () => c.rectangle(0, 0, 0, 0), jacket, darker(jacket));
      shade(c, () => { c.move_to(tw + 2, -166); c.curve_to(tw + 6, -100, tw - 4, -40, tw - 8, 10); c.line_to(14, 10); c.line_to(16, -70); c.line_to(26, -170); c.close_path(); }, () => c.rectangle(0, -200, 90, 230), jacket, darker(jacket));
    }
    if (!d.dress) { rrect(c, -tw + 8, -4, 2 * tw - 16, 14, 3); fs(c, hexc("3a2a22"), 2.6); }
    rrect(c, -15, -194, 30, 30, 8); fs(c, darker(skin, 0.86));
    if (d.tie || jacket) { poly(c, [[-24, -176], [0, -150], [24, -176], [0, -168]]); fs(c, shirt, 2.6); }
    if (d.bandana) { poly(c, [[-32, -176], [32, -176], [0, -142]]); fs(c, d.bandana, 2.6); rrect(c, -34, -184, 68, 15, 7); fs(c, d.bandana, 2.6); }
    if (d.holster) {
      shade(c, () => { c.move_to(-tw - 4, 12); c.line_to(-tw + 20, 12); c.line_to(-tw + 22, 76); c.line_to(-tw + 2, 82); c.close_path(); }, () => c.rectangle(-tw + 10, 0, 20, 90), hexc("7a4a2c"), hexc("5e3820"));
      rrect(c, -tw - 2, -6, 14, 26, 4); fs(c, hexc("2b2b2e"));
    }
    if (d.star) {
      const pts = []; for (let i = 0; i < 10; i++) { const r = i % 2 === 0 ? 14 : 6, a = -PI / 2 + i * PI / 5; pts.push([r * Math.cos(a) + 30, -120 + r * Math.sin(a)]); }
      poly(c, pts); fs(c, hexc("e8c04a"), 2.2);
    }
    c.save(); const hy = -238 + bob * 0.5;
    if (chibi) { c.translate(0, -175); c.scale(1.9, 1.9); c.translate(0, -40); } else c.translate(0, hy);
    const tilt = (ex.tilt || 0) * 0.06;
    c.rotate(Math.sin(t * 0.9 + ph) * 0.025 + tilt);
    head(c, d, t, ex, blink, chibi);
    c.restore();
    if (p.both_front) arm(c, -52 * wid, -150, p.ba1, p.ba2, sleeve, darker(sleeve), skin);
    arm(c, 52 * wid, -150, p.fa1, p.fa2, sleeve, darker(sleeve), skin);
    c.restore();
    c.restore();
  }
  // Near-black figure for dramatic beats (against a giant sun).
  function silhouetteOf(d) {
    const k = [0.08, 0.05, 0.1, 1], o = {};
    for (const [key, v] of Object.entries(d)) o[key] = Array.isArray(v) ? k : v;
    o.skin = "_sil"; SKINS._sil = k; return o;
  }

  // ======================= ENVIRONMENT =======================
  const r7 = rng(7);
  const STARS = Array.from({ length: 80 }, () => [r7() * DW * 1.4 - 100, r7() * 420, r7()]);
  const DUST = Array.from({ length: 90 }, () => [r7() * DW, r7() * DH, 1.2 + r7() * 2, r7() * 6.3, 8 + r7() * 14]);
  const MOODS = {
    dusk: { sky: ["3d2a5c", "c4566a", "f6a65a"], far: "7d4a72", near: "a65a6a", city: "4a2e52", win: "f6c46d", light: [1, 0.72, 0.4], dust: [1, 0.88, 0.65] },
    night: { sky: ["0f1430", "1d2550", "34407a"], far: "1c2448", near: "252f5c", city: "161c3a", win: "f2c46d", light: [0.8, 0.85, 1], dust: [0.8, 0.85, 1] },
    day: { sky: ["6fa8de", "a9d0ef", "dcecf6"], far: "8aa6c2", near: "a9bfd4", city: "7f97b3", win: "e6f0f8", light: [1, 0.97, 0.85], dust: [1, 1, 0.9] },
    gold: { sky: ["5a3a6a", "e07a5a", "ffc870"], far: "9a5a6a", near: "c47a6a", city: "5e3a50", win: "ffd88a", light: [1, 0.8, 0.5], dust: [1, 0.9, 0.7] },
  };
  function sky(c, m) {
    const [a, b, d] = m.sky, g = c.linear(0, 0, 0, DH * 0.8);
    g.add_color_stop_rgba(0, ...hexc(a)); g.add_color_stop_rgba(0.55, ...hexc(b)); g.add_color_stop_rgba(1, ...hexc(d));
    c.set_source(g); c.paint();
  }
  function glow(c, x, y, r, col, a = 0.55, k = 5) {
    const g = c.radial(x, y, r * 0.4, x, y, r * k);
    g.add_color_stop_rgba(0, col[0], col[1], col[2], a); g.add_color_stop_rgba(1, col[0], col[1], col[2], 0);
    c.set_source(g); c.paint();
  }
  function sun(c, x, y, r, m, moon = false) { glow(c, x, y, r, m.light); c.new_sub_path(); c.arc(x, y, r, 0, TAU); c.set_source_rgba(1, 0.95, moon ? 0.92 : 0.8, 1); c.fill(); }
  function cloud(c, x, y, s, col) {
    c.save(); c.translate(x, y); c.scale(s, s);
    for (const [dx, dy, r] of [[0, 0, 40], [45, -18, 48], [95, -6, 38], [135, 6, 28], [-35, 8, 26]]) { c.new_sub_path(); c.arc(dx, dy, r, 0, TAU); }
    c.rectangle(-60, 6, 220, 30); c.set_source_rgba(...col); c.fill(); c.restore();
  }
  function stars(c, a = 0.4) { for (const [x, y, s] of STARS) { c.new_sub_path(); c.arc(x, y, 1 + s, 0, TAU); c.set_source_rgba(1, 1, 1, a * s); c.fill(); } }
  const r11 = rng(11), SKYLINE = [];
  for (let x = -300; x < DW + 400;) { const w = 90 + Math.floor(r11() * 110), h = 180 + Math.floor(r11() * 300); SKYLINE.push([x, w, h, r11()]); x += w + Math.floor(r11() * 30) - 10; }
  const SKYLINE2 = SKYLINE.map(([x, w, h, r]) => [x + 60, w * 0.8, h * 0.7, r]);
  function skyline(c, base, m, t, far = false) {
    const col = hexc(far ? m.far : m.city);
    for (const [x, w, h] of (far ? SKYLINE2 : SKYLINE)) {
      const hh = h * (far ? 0.75 : 1);
      c.rectangle(x, base - hh, w, hh); c.set_source_rgba(...col); c.fill();
      if (!far) {
        const r = rng(Math.floor(x) + 1000);
        for (let wy = Math.floor(base - hh + 24); wy < base - 20; wy += 34)
          for (let wx = Math.floor(x + 14); wx < x + w - 20; wx += 30)
            if (r() < 0.38) { c.rectangle(wx, wy, 14, 18); c.set_source_rgba(...hexc(m.win, 0.85)); c.fill(); }
      }
    }
  }
  function vignette(c, s = 0.55, w = DW, h = DH) {
    const g = c.radial(w / 2, h / 2, h * 0.35, w / 2, h / 2, Math.max(w, h) * 1.05 * (h > w ? 0.6 : 1));
    g.add_color_stop_rgba(0, 0, 0, 0, 0); g.add_color_stop_rgba(1, 0.05, 0.02, 0.05, s); c.set_source(g); c.paint();
  }
  function dust(c, t, col, w = DW, h = DH) {
    for (const [x, y, r, ph, sp] of DUST) {
      const xx = ((x / DW * w + t * sp) % w + w) % w, yy = (((y / DH * h - t * sp * 0.6 + Math.sin(t + ph) * 12) % h) + h) % h;
      const a = 0.2 + 0.3 * (0.5 + 0.5 * Math.sin(t * 1.7 + ph));
      c.new_sub_path(); c.arc(xx, yy, r, 0, TAU); c.set_source_rgba(col[0], col[1], col[2], a); c.fill();
    }
  }
  function wall(c, col, floor_col, fy = 800) {
    let g = c.linear(0, 0, 0, fy); g.add_color_stop_rgba(0, ...darker(col, 0.8)); g.add_color_stop_rgba(1, ...col);
    c.rectangle(-600, -600, DW + 1200, fy + 600); c.set_source(g); c.fill();
    c.rectangle(-600, fy - 150, DW + 1200, 150); c.set_source_rgba(...darker(col, 0.86)); c.fill();
    c.move_to(-600, fy - 150); c.line_to(DW + 600, fy - 150); stroke(c, 3, darker(col, 0.6));
    g = c.linear(0, fy, 0, DH); g.add_color_stop_rgba(0, ...floor_col); g.add_color_stop_rgba(1, ...darker(floor_col, 0.7));
    c.rectangle(-600, fy, DW + 1200, DH + 600); c.set_source(g); c.fill();
    for (let i = -10; i < 36; i++) { c.move_to(i * 90, fy); c.line_to(i * 90 - 260 + (i * 90 - DW / 2) * 0.4, DH + 300); stroke(c, 2, darker(floor_col, 0.82)); }
    c.move_to(-600, fy); c.line_to(DW + 600, fy); stroke(c, 3);
  }
  function windowPane(c, x, y, w, h, m, t, city = true) {
    rrect(c, x - 14, y - 14, w + 28, h + 28, 6); fs(c, hexc("f0e6d6"));
    c.save(); rrect(c, x, y, w, h, 3); c.clip();
    c.translate(x, y); c.scale(w / DW, h / (DH * 0.8));
    // sky() paints the whole clip; inside the window that is the pane.
    const [a, b, d] = m.sky, g = c.linear(0, 0, 0, DH * 0.8);
    g.add_color_stop_rgba(0, ...hexc(a)); g.add_color_stop_rgba(0.55, ...hexc(b)); g.add_color_stop_rgba(1, ...hexc(d));
    c.rectangle(0, 0, DW, DH); c.set_source(g); c.fill();
    if (m === MOODS.night) { stars(c, 0.7); c.new_sub_path(); c.arc(DW * 0.75, 160, 60, 0, TAU); c.set_source_rgba(1, 0.95, 0.92, 1); c.fill(); }
    else { c.new_sub_path(); c.arc(DW * 0.7, 420, 80, 0, TAU); c.set_source_rgba(1, 0.95, 0.8, 1); c.fill(); }
    if (city) { skyline(c, DH * 0.8, m, t, true); skyline(c, DH * 0.8 + 40, m, t); }
    c.restore();
    rrect(c, x, y, w, h, 3); stroke(c, 4);
    c.move_to(x + w / 2, y); c.line_to(x + w / 2, y + h); c.move_to(x, y + h / 2); c.line_to(x + w, y + h / 2); stroke(c, 7, hexc("f0e6d6"));
    rrect(c, x - 24, y + h + 10, w + 48, 18, 4); fs(c, hexc("e2d6c4"));
  }
  function lamp(c, x, y, on = true) {
    if (on) glow(c, x, y - 120, 60, [1, 0.85, 0.5], 0.45, 5);
    rrect(c, x - 8, y - 110, 16, 110, 4); fs(c, hexc("5a4a3a"));
    rrect(c, x - 40, y - 10, 80, 14, 6); fs(c, hexc("5a4a3a"));
    poly(c, [[x - 55, y - 110], [x + 55, y - 110], [x + 34, y - 180], [x - 34, y - 180]]); fs(c, hexc("f2d79a"));
  }
  function couch(c, x, y, col) {
    rrect(c, x, y - 170, 520, 120, 30); fs(c, darker(col, 0.85));
    rrect(c, x - 20, y - 90, 560, 70, 24); fs(c, col);
    for (const dx of [-40, 500]) { rrect(c, x + dx, y - 140, 60, 120, 26); fs(c, darker(col, 0.9)); }
    for (const dx of [10, 490]) { rrect(c, x + dx, y - 24, 20, 24, 4); fs(c, hexc("3a2a22")); }
  }
  function desk(c, x, y) {
    rrect(c, x, y - 180, 560, 26, 6); fs(c, hexc("8a5a3a"));
    for (const dx of [20, 520]) { rrect(c, x + dx, y - 156, 20, 156, 4); fs(c, hexc("6a4228")); }
    rrect(c, x + 180, y - 360, 220, 150, 8); fs(c, hexc("2e3240"));
    rrect(c, x + 192, y - 348, 196, 126, 4); c.set_source_rgba(...hexc("7ab8e0")); c.fill();
    for (let i = 0; i < 4; i++) { c.rectangle(x + 206, y - 334 + i * 26, 120 - i * 18, 10); c.set_source_rgba(1, 1, 1, 0.7); c.fill(); }
    rrect(c, x + 276, y - 210, 28, 30, 4); fs(c, hexc("2e3240"));
    rrect(c, x + 440, y - 232, 40, 52, 8); fs(c, hexc("e8e0d4"));
  }
  function plant(c, x, y) {
    rrect(c, x - 34, y - 80, 68, 80, 8); fs(c, hexc("c4704a"));
    for (const a of [-0.9, -0.45, 0, 0.45, 0.9]) { c.save(); c.translate(x, y - 78); c.rotate(a); c.scale(0.45, 1); c.new_sub_path(); c.arc(0, -60, 50, 0, TAU); c.restore(); fs(c, hexc("5a8a4a"), 2.6); }
  }
  function frame_pic(c, x, y, w, h, col) { rrect(c, x, y, w, h, 4); fs(c, hexc("6a4a34")); rrect(c, x + 10, y + 10, w - 20, h - 20, 2); fs(c, col, 2); }
  function street(c, m, t) {
    sky(c, m);
    if (m === MOODS.night) { stars(c); sun(c, 1500, 180, 55, m, true); } else sun(c, 1250, 560, 75, m);
    const near = hexc(m.near);
    cloud(c, 250 + t * 6, 160, 1.1, [near[0], near[1], near[2], 0.45]); cloud(c, 1350 + t * 4, 110, 1.3, [near[0], near[1], near[2], 0.4]);
    skyline(c, 760, m, t, true); skyline(c, 790, m, t);
  }
  function ground_street(c) {
    c.rectangle(-600, 790, DW + 1200, 60); c.set_source_rgba(...hexc("8a8a90")); c.fill();
    c.move_to(-600, 790); c.line_to(DW + 600, 790); stroke(c, 3);
    const g = c.linear(0, 850, 0, DH); g.add_color_stop_rgba(0, ...hexc("4a4a54")); g.add_color_stop_rgba(1, ...hexc("2e2e36"));
    c.rectangle(-600, 850, DW + 1200, DH + 600); c.set_source(g); c.fill();
    c.move_to(-600, 850); c.line_to(DW + 600, 850); stroke(c, 3);
    for (let i = -5; i < 17; i++) { rrect(c, i * 190, 960, 100, 12, 4); c.set_source_rgba(0.95, 0.85, 0.5, 0.8); c.fill(); }
  }
  function streetlamp(c, x, on = true) {
    if (on) glow(c, x + 40, 420, 50, [1, 0.85, 0.5], 0.5, 5);
    rrect(c, x - 7, 420, 14, 380, 4); fs(c, hexc("2e2e36"));
    c.move_to(x, 430); c.curve_to(x, 400, x + 30, 395, x + 46, 405); stroke(c, 8, hexc("2e2e36"));
    rrect(c, x + 28, 402, 36, 18, 6); fs(c, hexc("ffe0a0"));
  }
  function stage(c, t) {
    c.set_source_rgba(...hexc("241a2a")); c.paint();
    glow(c, DW / 2, 500, 200, [1, 0.85, 0.6], 0.45, 4);
    const g = c.linear(0, 820, 0, DH); g.add_color_stop_rgba(0, ...hexc("8a5a3a")); g.add_color_stop_rgba(1, ...hexc("4a2e20"));
    c.rectangle(-600, 820, DW + 1200, DH + 600); c.set_source(g); c.fill(); c.move_to(-600, 820); c.line_to(DW + 600, 820); stroke(c, 3);
    for (const s of [-1, 1]) {
      for (let i = 0; i < 6; i++) {
        const xx = s > 0 ? DW - i * 46 : i * 46;
        c.move_to(xx, -400); c.curve_to(xx + 30, 300, xx - 20, 600, xx + 10, 840); c.line_to(xx + 50, 840);
        c.curve_to(xx + 20, 600, xx + 70, 300, xx + 46, -400); c.close_path(); fs(c, i % 2 ? hexc("9a2a2a") : hexc("7a1e22"), 2.5);
      }
    }
    for (let i = -2; i < 16; i++) { const xx = i * 150 - 20; c.move_to(xx, 0); c.curve_to(xx + 40, 90, xx + 110, 90, xx + 150, 0); c.close_path(); fs(c, hexc("8a2226"), 2.5); }
  }
  function plain(c, col1, col2, w = DW, h = DH) {
    const g = c.radial(w / 2, h * 0.45, 100, w / 2, h / 2, Math.max(w, h) * 1.0);
    g.add_color_stop_rgba(0, ...hexc(col1)); g.add_color_stop_rgba(1, ...hexc(col2)); c.set_source(g); c.paint();
  }

  // ======================= OVERLAYS =======================
  const pop = (t, t0, d = 0.28) => back_out((t - t0) / d);
  function shadow_rect(c, x, y, w, h, r, a = 0.3) { c.save(); c.translate(6, 8); rrect(c, x, y, w, h, r); c.set_source_rgba(0, 0, 0, a); c.fill(); c.restore(); }
  function tag(c, t, t0, x, y, title, sub = null, rot = -0.05) {
    if (t < t0) return;
    const s = pop(t, t0); c.save(); c.translate(x, y); c.rotate(rot); c.scale(S(s), S(s));
    font(c, 38); let w = Math.max(c.text_extents(title).x_advance, 140) + 52; const h = sub ? 92 : 64;
    if (sub) { font(c, 20, false); w = Math.max(w, c.text_extents(sub).x_advance + 52); }
    shadow_rect(c, -w / 2, -h / 2, w, h, 14); rrect(c, -w / 2, -h / 2, w, h, 14); c.set_source_rgb(0.98, 0.97, 0.94); c.fill_preserve(); stroke(c, 4);
    text_c(c, title, 0, sub ? -6 : 14, 38);
    if (sub) text_c(c, sub, 0, 30, 20, [0.35, 0.3, 0.28, 1], false);
    c.restore();
  }
  function stamp(c, t, t0, x, y, txt, rot = 0.07, col = [0.78, 0.15, 0.13, 1], size = 34) {
    if (t < t0) return;
    const sc = t - t0 < 0.18 ? lerp(2.2, 1, ease((t - t0) / 0.18)) : 1, a = clamp((t - t0) / 0.12);
    c.save(); c.translate(x, y); c.rotate(rot); c.scale(sc, sc);
    font(c, size); const w = c.text_extents(txt).x_advance + 56, h = size * 2;
    rrect(c, -w / 2, -h / 2, w, h, 6); c.set_source_rgba(0.98, 0.95, 0.88, 0.95 * a); c.fill();
    for (const o of [0, 7]) { rrect(c, -w / 2 + o / 2, -h / 2 + o / 2, w - o, h - o, 6); c.set_source_rgba(col[0], col[1], col[2], a); c.set_line_width(o === 0 ? 5 : 2.5); c.stroke(); }
    text_c(c, txt, 0, size * 0.36, size, [col[0], col[1], col[2], a]);
    c.restore();
  }
  function bubble(c, t, t0, t1, x, y, txt, tip = null, size = 34, maxw = 620, think = false, rot = -0.02) {
    if (t < t0 || t > t1 + 0.01) return;
    const s = pop(t, t0, 0.3) * (1 - ease((t - (t1 - 0.2)) / 0.2));
    const lines = wrap(c, txt, size, maxw);
    font(c, size); const lw = Math.max(...lines.map((l) => c.text_extents(l).x_advance));
    const w = lw + 80, h = lines.length * size * 1.3 + 46;
    const nch = Math.floor(txt.length * clamp((t - t0) / Math.min(0.6, (t1 - t0) * 0.3)));
    c.save(); c.translate(x, y); c.scale(S(s), S(s)); c.rotate(rot);
    let bx = 0;
    if (think) {
      if (tip) for (let i = 0; i < 3; i++) { const r = [16, 11, 7][i], fx = lerp(0, tip[0], 0.45 + i * 0.2), fy = lerp(h / 2, tip[1], 0.45 + i * 0.2); c.new_sub_path(); c.arc(fx, fy, r, 0, TAU); c.set_source_rgb(0.99, 0.99, 0.97); c.fill_preserve(); stroke(c, 3.5); }
      shadow_rect(c, -w / 2, -h / 2, w, h, h / 2, 0.2);
      rrect(c, -w / 2, -h / 2, w, h, Math.min(h / 2, 50)); c.set_source_rgb(0.99, 0.99, 0.97); c.fill_preserve(); stroke(c, 4);
    } else {
      shadow_rect(c, -w / 2, -h / 2, w, h, Math.min(h / 2, 45), 0.2);
      if (tip) { bx = clamp(tip[0] * 0.3, -w / 2 + 50, w / 2 - 80); c.move_to(bx - 26, h / 2 - 6); c.line_to(tip[0], tip[1]); c.line_to(bx + 26, h / 2 - 6); c.close_path(); c.set_source_rgb(0.99, 0.99, 0.97); c.fill_preserve(); stroke(c, 4); }
      rrect(c, -w / 2, -h / 2, w, h, Math.min(h / 2, 45)); c.set_source_rgb(0.99, 0.99, 0.97); c.fill_preserve(); stroke(c, 4);
      if (tip) { c.move_to(bx - 22, h / 2 - 2); c.line_to(bx + 22, h / 2 - 2); c.set_source_rgb(0.99, 0.99, 0.97); c.set_line_width(8); c.stroke(); }
    }
    let shown = 0; font(c, size);
    lines.forEach((l, i) => {
      const part = l.slice(0, Math.max(0, nch - shown)); shown += l.length + 1;
      const y0 = -h / 2 + 23 + size * 1.05 + i * size * 1.3;
      c.move_to(-lw / 2, y0); c.set_source_rgb(...LINE); c.show_text(part);
    });
    c.restore();
  }
  function caption(c, t, t0, t1, txt, x, y, size = 46, col = [1, 1, 1, 1], maxw = 1400) {
    if (t < t0 || t > t1) return;
    const s = pop(t, t0, 0.3) * (1 - ease((t - (t1 - 0.2)) / 0.2));
    const lines = wrap(c, txt, size, maxw); font(c, size);
    const lw = Math.max(...lines.map((l) => c.text_extents(l).x_advance)), h = lines.length * size * 1.25 + 34;
    c.save(); c.translate(x, y); c.scale(S(s), S(s)); c.rotate(-0.012);
    rrect(c, -lw / 2 - 36, -h / 2, lw + 72, h, 12); c.set_source_rgba(0.1, 0.07, 0.1, 0.82); c.fill();
    lines.forEach((l, i) => text_c(c, l, 0, -h / 2 + 17 + size * 0.95 + i * size * 1.25, size, col));
    c.restore();
  }
  function counter(c, t, t0, t1, x, y, a, b, prefix = "$", suffix = "", size = 96, col = [1, 0.86, 0.35, 1], decimals = 0) {
    if (t < t0) return;
    const v = lerp(a, b, ease((t - t0) / Math.max(0.5, (t1 - t0) * 0.6))), s = pop(t, t0);
    // Years read as 2011, not 2,011.
    const year = Number.isInteger(b) && b >= 1000 && b <= 2100;
    const txt = prefix + v.toLocaleString("en-US", { minimumFractionDigits: decimals, maximumFractionDigits: decimals, useGrouping: !year }) + suffix;
    c.save(); c.translate(x, y); c.scale(S(s), S(s));
    font(c, size); const e = c.text_extents(txt);
    c.move_to(-e.x_advance / 2 + 5, 6); c.set_source_rgba(0, 0, 0, 0.45); c.show_text(txt);
    c.move_to(-e.x_advance / 2, 0); c.set_source_rgb(col[0], col[1], col[2]); c.show_text(txt);
    c.restore();
  }
  function bigword(c, t, t0, x, y, txt, size = 84, col = [1, 1, 1, 1], rot = -0.03, t1 = null, maxw = 1700) {
    if (t < t0 || (t1 && t > t1)) return;
    let s = pop(t, t0); if (t1) s *= 1 - ease((t - (t1 - 0.2)) / 0.2);
    font(c, size); while (c.text_extents(txt).x_advance > maxw && size > 24) { size *= 0.92; font(c, size); }
    c.save(); c.translate(x, y); c.rotate(rot); c.scale(S(s), S(s));
    const e = c.text_extents(txt);
    c.move_to(-e.x_advance / 2 + 5, 7); c.set_source_rgba(0, 0, 0, 0.45); c.show_text(txt);
    c.move_to(-e.x_advance / 2, 0); c.set_source_rgba(col[0], col[1], col[2], col[3] ?? 1); c.show_text(txt);
    c.restore();
  }
  function arrow_label(c, t, t0, x, y, tx, ty, txt) {
    if (t < t0) return;
    const k = ease((t - t0) / 0.4);
    c.move_to(x, y + 14); const ex = lerp(x, tx, k), ey = lerp(y + 14, ty, k), mx = (x + tx) / 2 + 40, my = (y + ty) / 2;
    c.curve_to(mx, my, mx, my, ex, ey); stroke(c, 5, [1, 1, 1, 1]);
    if (k > 0.95) { const a = Math.atan2(ty - my, tx - mx); for (const da of [2.6, -2.6]) { c.move_to(tx, ty); c.line_to(tx + 22 * Math.cos(a + da), ty + 22 * Math.sin(a + da)); stroke(c, 5, [1, 1, 1, 1]); } }
    bigword(c, t, t0, x, y - 4, txt, 40);
  }
  const ICONS = ["money", "bag", "house", "heart", "shield", "clock", "trophy", "scale", "question", "bill", "warning", "phone", "briefcase", "gear", "book", "lock", "handshake", "brain", "moon", "coffee", "letter", "globe", "chart", "bulb"];
  function icon(c, t, t0, x, y, kind, s = 1.0, t1 = null) {
    if (t < t0 || (t1 && t > t1)) return;
    let k = pop(t, t0) * s; if (t1) k *= 1 - ease((t - (t1 - 0.2)) / 0.2);
    c.save(); c.translate(x, y + Math.sin(t * 2 + x) * 4); c.scale(S(k), S(k));
    // A badge behind every icon, so each reads as a sticker, not a stray shape.
    c.new_sub_path(); c.arc(4, 8, 98, 0, TAU); c.set_source_rgba(0, 0, 0, 0.25); c.fill();
    c.new_sub_path(); c.arc(0, 0, 98, 0, TAU); fs(c, hexc("fbf3e2"), 5);
    switch (kind) {
      case "money":
        for (let i = 0; i < 3; i++) { c.save(); c.translate(i * 14 - 14, -i * 10); c.rotate(-0.15 + i * 0.12); rrect(c, -70, -38, 140, 76, 6); fs(c, hexc("7ab06a")); c.new_sub_path(); c.arc(0, 0, 20, 0, TAU); fs(c, hexc("a8d098"), 2.5); text_c(c, "$", 0, 11, 30, hexc("3a6a2e")); c.restore(); }
        break;
      case "bag":
        c.move_to(-60, 60); c.curve_to(-80, -10, -40, -40, -20, -50); c.line_to(20, -50); c.curve_to(40, -40, 80, -10, 60, 60); c.close_path(); fs(c, hexc("d9b56a"));
        rrect(c, -26, -70, 52, 24, 8); fs(c, hexc("b8944a")); text_c(c, "$", 0, 30, 60, hexc("6a4a1e")); break;
      case "house":
        rrect(c, -70, -30, 140, 100, 4); fs(c, hexc("f0e2c4")); poly(c, [[-90, -26], [0, -100], [90, -26]]); fs(c, hexc("c4504a"));
        rrect(c, -18, 14, 36, 56, 3); fs(c, hexc("8a5a3a")); rrect(c, 28, -10, 30, 28, 3); fs(c, hexc("f6d26a")); break;
      case "heart": c.move_to(0, 50); c.curve_to(-90, -10, -50, -80, 0, -36); c.curve_to(50, -80, 90, -10, 0, 50); fs(c, hexc("e05a5a")); break;
      case "shield":
        c.move_to(0, -70); c.curve_to(40, -50, 60, -50, 64, -46); c.curve_to(64, 20, 30, 60, 0, 76); c.curve_to(-30, 60, -64, 20, -64, -46);
        c.curve_to(-60, -50, -40, -50, 0, -70); fs(c, hexc("5a8ac4")); c.move_to(-24, 0); c.line_to(-6, 20); c.line_to(28, -20); stroke(c, 8, [1, 1, 1, 1]); break;
      case "clock": {
        c.new_sub_path(); c.arc(0, 0, 66, 0, TAU); fs(c, hexc("f6ecd6"), 6);
        const a = t * 2; c.move_to(0, 0); c.line_to(40 * Math.sin(a), -40 * Math.cos(a)); c.move_to(0, 0); c.line_to(0, -28); stroke(c, 6); break;
      }
      case "trophy":
        c.move_to(-50, -60); c.line_to(50, -60); c.curve_to(50, 10, 20, 30, 0, 30); c.curve_to(-20, 30, -50, 10, -50, -60); fs(c, hexc("e8c04a"));
        rrect(c, -10, 30, 20, 30, 3); fs(c, hexc("c89a2a")); rrect(c, -40, 58, 80, 18, 4); fs(c, hexc("6a4a2a")); text_c(c, "★", 0, -6, 40, [1, 1, 1, 1]); break;
      case "scale": {
        rrect(c, -6, -80, 12, 150, 3); fs(c, hexc("c8a24a")); rrect(c, -50, 66, 100, 14, 4); fs(c, hexc("8a6a2a"));
        const tl = Math.sin(t * 1.5) * 0.12; c.save(); c.translate(0, -76); c.rotate(tl);
        c.move_to(-110, 0); c.line_to(110, 0); stroke(c, 7, hexc("8a6a2a"));
        for (const s_ of [-1, 1]) {
          c.move_to(s_ * 110, 0); c.line_to(s_ * 110 - 34, 70); c.move_to(s_ * 110, 0); c.line_to(s_ * 110 + 34, 70); stroke(c, 2.5);
          c.move_to(s_ * 110 - 44, 70); c.curve_to(s_ * 110 - 30, 96, s_ * 110 + 30, 96, s_ * 110 + 44, 70); c.close_path(); fs(c, hexc("e0c060"));
        }
        c.restore(); break;
      }
      case "question": text_c(c, "?", 0, 30, 130, [1, 1, 1, 1]); break;
      case "bill":
        rrect(c, -60, -80, 120, 160, 6); fs(c, [1, 1, 1, 1]);
        for (let i = 0; i < 5; i++) { c.rectangle(-40, -50 + i * 22, 80 - (i % 2) * 30, 8); c.set_source_rgba(0.6, 0.6, 0.6, 1); c.fill(); }
        text_c(c, "DUE", 0, 70, 26, [0.8, 0.2, 0.2, 1]); break;
      case "warning": poly(c, [[0, -70], [74, 60], [-74, 60]]); fs(c, hexc("f2c43a")); text_c(c, "!", 0, 46, 80, LINE); break;
      case "phone": rrect(c, -40, -74, 80, 148, 14); fs(c, hexc("2e3240")); rrect(c, -32, -62, 64, 118, 6); c.set_source_rgba(...hexc("7ab8e0")); c.fill(); break;
      case "briefcase": rrect(c, -80, -40, 160, 110, 10); fs(c, hexc("7a4a2c")); rrect(c, -26, -64, 52, 30, 8); stroke(c, 7); c.move_to(-80, 0); c.line_to(80, 0); stroke(c, 3); break;
      case "gear":
        for (let i = 0; i < 8; i++) { c.save(); c.rotate(i * PI / 4 + t); rrect(c, -14, -74, 28, 30, 4); fs(c, hexc("9aa4b0")); c.restore(); }
        c.new_sub_path(); c.arc(0, 0, 54, 0, TAU); fs(c, hexc("9aa4b0")); c.new_sub_path(); c.arc(0, 0, 20, 0, TAU); fs(c, hexc("5a6470")); break;
      case "book": rrect(c, -80, -56, 160, 112, 6); fs(c, hexc("8a3a3a")); rrect(c, -70, -46, 140, 92, 4); fs(c, hexc("f6ecd6"), 2); c.move_to(0, -46); c.line_to(0, 46); stroke(c, 3); break;
      case "lock": c.new_sub_path(); c.arc(0, -30, 34, PI, 0); stroke(c, 12, hexc("9aa4b0")); rrect(c, -52, -30, 104, 90, 10); fs(c, hexc("e8c04a")); break;
      case "handshake":
        // Two sleeves meeting in a clasp.
        c.save(); c.rotate(-0.35); rrect(c, -92, -22, 60, 44, 6); fs(c, hexc("4a6fa5"), 3); rrect(c, -36, -24, 62, 48, 22); fs(c, hexc("e0ac82"), 3); c.restore();
        c.save(); c.rotate(0.35); rrect(c, 32, -22, 60, 44, 6); fs(c, hexc("c0533a"), 3); rrect(c, -26, -20, 62, 44, 22); fs(c, hexc("8d5a3b"), 3); c.restore();
        for (let i = 0; i < 3; i++) { c.move_to(-8 + i * 12, -14); c.line_to(-4 + i * 12, 12); stroke(c, 3); }
        break;
      // Added for general explainers (same flat style).
      case "brain":
        for (const [dx, dy, r] of [[-30, -20, 38], [20, -30, 40], [45, 10, 32], [-45, 18, 30], [0, 20, 36]]) { c.new_sub_path(); c.arc(dx, dy, r, 0, TAU); }
        fs(c, hexc("f0a0b0")); c.move_to(0, -64); c.curve_to(-10, -30, 12, 0, 0, 50); stroke(c, 4, hexc("b06070")); break;
      case "moon": c.new_sub_path(); c.arc(0, 0, 64, 0, TAU); fs(c, hexc("f6e6a6")); c.save(); c.new_sub_path(); c.arc(30, -20, 58, 0, TAU); c.set_source_rgba(...hexc("1d2550")); c.fill(); c.restore(); break;
      case "coffee":
        rrect(c, -50, -40, 100, 100, 12); fs(c, hexc("f4efe6")); c.new_sub_path(); c.arc(56, 8, 22, -PI / 2, PI / 2); stroke(c, 8, LINE);
        c.rectangle(-42, -32, 84, 14); c.set_source_rgba(...hexc("6a3a22")); c.fill();
        for (const dx of [-18, 0, 18]) { c.move_to(dx, -56); c.curve_to(dx - 10, -70, dx + 10, -80, dx, -96); stroke(c, 4, [1, 1, 1, 0.8]); } break;
      case "letter":
        rrect(c, -80, -54, 160, 108, 6); fs(c, hexc("f6ecd6")); c.move_to(-80, -54); c.line_to(0, 10); c.line_to(80, -54); stroke(c, 3.2);
        c.new_sub_path(); c.arc(0, 18, 12, 0, TAU); fs(c, hexc("c4403a"), 2); break;
      case "globe":
        c.new_sub_path(); c.arc(0, 0, 66, 0, TAU); fs(c, hexc("6aa8d8"));
        c.move_to(-30, -40); c.curve_to(0, -50, 20, -20, -10, 0); c.curve_to(-30, 20, -40, -10, -30, -40); c.close_path(); fs(c, hexc("7ab06a"), 2.4);
        c.move_to(20, 20); c.curve_to(50, 10, 50, 40, 30, 50); c.curve_to(10, 50, 0, 30, 20, 20); c.close_path(); fs(c, hexc("7ab06a"), 2.4); break;
      case "chart":
        rrect(c, -80, -70, 160, 140, 8); fs(c, hexc("f6ecd6"));
        [[-50, 30], [-15, 50], [20, 80], [55, 110]].forEach(([x, h], i) => { c.rectangle(x - 12, 50 - h, 24, h); c.set_source_rgba(...hexc(i === 3 ? "e05a5a" : "5a8ac4")); c.fill(); }); break;
      case "bulb":
        glow(c, 0, -10, 30, [1, 0.9, 0.5], 0.35, 3);
        c.new_sub_path(); c.arc(0, -16, 46, PI * 0.8, PI * 2.2); c.line_to(20, 40); c.line_to(-20, 40); c.close_path(); fs(c, hexc("f6d26a"));
        rrect(c, -22, 40, 44, 26, 6); fs(c, hexc("9aa4b0")); break;
      default: text_c(c, "?", 0, 30, 130, [1, 1, 1, 1]);
    }
    c.restore();
  }

  window.GK = {
    W: DW, H: DH, LINE, PI, TAU, hexc, clamp, ease, back_out, lerp, S, rng, rrect, poly, stroke, fs, shade, darker, font, text_c, wrap,
    SKINS, CAST, POSES, EXPR, character, MOODS, sky, glow, sun, cloud, stars, skyline, vignette, dust, wall, windowPane, lamp, couch, desk,
    plant, frame_pic, street, ground_street, streetlamp, stage, plain, pop, shadow_rect, tag, stamp, bubble, caption, counter, bigword,
    arrow_label, icon, ICONS,
  };
})();
