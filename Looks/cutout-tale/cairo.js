// A small cairo-style context over Canvas 2D, so the GrowKaz cutout engine
// (written for pycairo) ports line for line. Differences it hides:
//  - cairo's fill(), stroke() and clip() consume the path; Canvas keeps it.
//  - cairo has one "source" for fill and stroke; colours are 0–1 tuples.
//  - new_sub_path() drops the current point so the next arc doesn't join.
//  - show_text() draws at the current point and advances it.
"use strict";
(function () {
  function css(r, g, b, a) {
    const k = (v) => Math.round(Math.max(0, Math.min(1, v)) * 255);
    return `rgba(${k(r)},${k(g)},${k(b)},${a === undefined ? 1 : Math.max(0, Math.min(1, a))})`;
  }

  class Cairo {
    constructor(ctx) {
      this.x = ctx; this.cx = 0; this.cy = 0; this.fresh = true;
      this.fontFamily = "Poppins"; this.fontWeight = 700; this.fontSize = 20;
      ctx.lineJoin = "round"; ctx.lineCap = "round";
      ctx.beginPath();
    }
    // paths
    new_path() { this.x.beginPath(); this.fresh = true; }
    new_sub_path() { this.fresh = true; }
    move_to(x, y) { this.x.moveTo(x, y); this.cx = x; this.cy = y; this.fresh = false; }
    line_to(x, y) {
      if (this.fresh) this.x.moveTo(x, y); else this.x.lineTo(x, y);
      this.cx = x; this.cy = y; this.fresh = false;
    }
    curve_to(a, b, c, d, e, f) {
      if (this.fresh) this.x.moveTo(this.cx, this.cy);
      this.x.bezierCurveTo(a, b, c, d, e, f); this.cx = e; this.cy = f; this.fresh = false;
    }
    arc(x, y, r, a0, a1) {
      if (this.fresh) this.x.moveTo(x + r * Math.cos(a0), y + r * Math.sin(a0));
      this.x.arc(x, y, Math.max(0, r), a0, a1);
      this.cx = x + r * Math.cos(a1); this.cy = y + r * Math.sin(a1); this.fresh = false;
    }
    close_path() { this.x.closePath(); }
    rectangle(x, y, w, h) { this.x.rect(x, y, w, h); this.fresh = true; }
    // painting
    set_source_rgb(r, g, b) { this.set_source_rgba(r, g, b, 1); }
    set_source_rgba(r, g, b, a) { const s = css(r, g, b, a); this.x.fillStyle = s; this.x.strokeStyle = s; }
    set_source(g) { this.x.fillStyle = g; this.x.strokeStyle = g; }
    set_line_width(w) { this.x.lineWidth = w; }
    set_line_join() { this.x.lineJoin = "round"; }
    set_line_cap() { this.x.lineCap = "round"; }
    fill() { this.x.fill(); this.new_path(); }
    fill_preserve() { this.x.fill(); }
    stroke() { this.x.stroke(); this.new_path(); }
    stroke_preserve() { this.x.stroke(); }
    clip() { this.x.clip(); this.new_path(); }
    paint() {
      this.x.save(); this.x.setTransform(1, 0, 0, 1, 0, 0);
      this.x.fillRect(0, 0, this.x.canvas.width, this.x.canvas.height); this.x.restore();
    }
    paint_alpha(a) { this.x.save(); this.x.globalAlpha *= a; this.paint(); this.x.restore(); }
    // state
    save() { this.x.save(); }
    restore() { this.x.restore(); }
    translate(x, y) { this.x.translate(x, y); }
    scale(x, y) { this.x.scale(x, y === undefined ? x : y); }
    rotate(a) { this.x.rotate(a); }
    // text
    select_font_face(family, slant, bold) { this.fontWeight = bold ? 700 : 400; this._font(); }
    set_font_size(s) { this.fontSize = s; this._font(); }
    _font() { this.x.font = `${this.fontWeight} ${this.fontSize}px ${this.fontFamily}, "Arial Black", sans-serif`; }
    text_extents(s) {
      const m = this.x.measureText(s);
      return {
        x_bearing: -m.actualBoundingBoxLeft, y_bearing: -m.actualBoundingBoxAscent,
        width: m.actualBoundingBoxLeft + m.actualBoundingBoxRight,
        height: m.actualBoundingBoxAscent + m.actualBoundingBoxDescent, x_advance: m.width, y_advance: 0,
      };
    }
    show_text(s) {
      this.x.textAlign = "left"; this.x.textBaseline = "alphabetic";
      this.x.fillText(s, this.cx, this.cy);
      this.cx += this.x.measureText(s).width; this.new_path();
    }
    // gradients (cairo API shape)
    linear(x0, y0, x1, y1) { return gradient(this.x.createLinearGradient(x0, y0, x1, y1)); }
    radial(x0, y0, r0, x1, y1, r1) { return gradient(this.x.createRadialGradient(x0, y0, r0, x1, y1, r1)); }
  }
  function gradient(g) {
    g.add_color_stop_rgba = (o, r, gg, b, a) => g.addColorStop(Math.max(0, Math.min(1, o)), css(r, gg, b, a));
    return g;
  }
  window.Cairo = Cairo;
  window.cssColor = css;
})();
