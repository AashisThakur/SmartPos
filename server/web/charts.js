/* Marwar POS — tiny dependency-free formatting + inline-SVG chart helpers. */
(function () {
  "use strict";
  const NS = "http://www.w3.org/2000/svg";

  // ------------------------------------------------------------------ formatting
  function groupIN(s) { // Indian digit grouping: 12,34,567
    if (s.length <= 3) return s;
    const last3 = s.slice(-3);
    return s.slice(0, -3).replace(/\B(?=(\d{2})+(?!\d))/g, ",") + "," + last3;
  }
  function inr(paise, decimals = 2) {
    const neg = paise < 0;
    const p = Math.abs(Math.round(paise || 0));
    let s;
    if (decimals) s = "₹" + groupIN(String(Math.floor(p / 100))) + "." + String(p % 100).padStart(2, "0");
    else s = "₹" + groupIN(String(Math.floor((p + 50) / 100)));
    return (neg ? "−" : "") + s;
  }
  function inrCompact(paise) {
    const r = (paise || 0) / 100;
    const a = Math.abs(r);
    const trim = (x, d) => x.toFixed(d).replace(/\.0+$/, "").replace(/(\.\d*?)0+$/, "$1");
    // thresholds sit just below the next unit so rounding never prints "100K" or "100L"
    if (a >= 9.995e6) return "₹" + trim(r / 1e7, 2) + " Cr";
    if (a >= 99500) return "₹" + trim(r / 1e5, a >= 995000 ? 1 : 2) + "L";
    if (a >= 999.5) return "₹" + trim(r / 1e3, a >= 9950 ? 0 : 1) + "K";
    return "₹" + trim(r, 0);
  }
  function int(n) { return groupIN(String(Math.round(n || 0))); }
  function pct(n, d = 1) { return (n * 100).toFixed(d).replace(/\.0$/, "") + "%"; }
  const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  function parseDay(iso) { const [y, m, d] = iso.split("-").map(Number); return new Date(Date.UTC(y, m - 1, d)); }
  function dayLabel(iso, withDow) {
    const d = parseDay(iso);
    return (withDow ? DAYS[d.getUTCDay()] + ", " : "") + d.getUTCDate() + " " + MONTHS[d.getUTCMonth()];
  }
  function hourLabel(h) { const hh = h % 12 === 0 ? 12 : h % 12; return hh + (h < 12 ? " am" : " pm"); }

  // ------------------------------------------------------------------ svg utils
  function el(tag, attrs, parent) {
    const n = document.createElementNS(NS, tag);
    for (const k in attrs || {}) n.setAttribute(k, attrs[k]);
    if (parent) parent.appendChild(n);
    return n;
  }
  function text(parent, x, y, str, attrs) {
    const t = el("text", Object.assign({ x, y }, attrs || {}), parent);
    t.textContent = str;
    return t;
  }
  function niceScale(max, ticks = 4) {
    if (max <= 0) return { max: 1, step: 1 / ticks };
    const raw = max / ticks;
    const mag = Math.pow(10, Math.floor(Math.log10(raw)));
    const norm = raw / mag;
    const step = (norm <= 1 ? 1 : norm <= 2 ? 2 : norm <= 2.5 ? 2.5 : norm <= 5 ? 5 : 10) * mag;
    return { max: Math.ceil(max / step) * step, step };
  }
  function topRoundedBar(x, y, w, h, r) {
    r = Math.max(0, Math.min(r, w / 2, h));
    return `M${x},${y + h}V${y + r}Q${x},${y} ${x + r},${y}H${x + w - r}Q${x + w},${y} ${x + w},${y + r}V${y + h}Z`;
  }

  // ------------------------------------------------------------------ tooltip
  const Tip = {
    node: null,
    show(evt, title, rows) {
      const n = this.node || (this.node = document.getElementById("tooltip"));
      n.replaceChildren();
      if (title) { const t = document.createElement("div"); t.className = "tt-title"; t.textContent = title; n.appendChild(t); }
      for (const r of rows) {
        const row = document.createElement("div"); row.className = "tt-row";
        if (r.color) { const k = document.createElement("span"); k.className = "tt-key"; k.style.background = r.color; row.appendChild(k); }
        const b = document.createElement("b"); b.textContent = r.value; row.appendChild(b);
        if (r.label) { const s = document.createElement("span"); s.className = "tt-sec"; s.textContent = r.label; row.appendChild(s); }
        n.appendChild(row);
      }
      n.hidden = false;
      this.move(evt);
    },
    move(evt) {
      const n = this.node; if (!n || n.hidden) return;
      const pad = 14, w = n.offsetWidth, h = n.offsetHeight;
      let x = evt.clientX + pad, y = evt.clientY - h - pad;
      if (x + w > window.innerWidth - 8) x = evt.clientX - w - pad;
      if (y < 8) y = evt.clientY + pad;
      n.style.left = x + "px"; n.style.top = y + "px";
    },
    hide() { if (this.node) this.node.hidden = true; },
  };

  // ------------------------------------------------------------------ area / line chart
  // points: [{key, label, title, value, rows?:[...]}]
  function areaChart(host, points, opt = {}) {
    host.replaceChildren();
    const W = Math.max(280, host.clientWidth), H = opt.height || 260;
    const m = { l: 58, r: 18, t: 22, b: 30 };
    const iw = W - m.l - m.r, ih = H - m.t - m.b;
    const color = opt.color || "#A3303D";
    const svg = el("svg", { viewBox: `0 0 ${W} ${H}`, height: H, role: "img", "aria-label": opt.ariaLabel || "chart" }, host);
    const id = "g" + Math.random().toString(36).slice(2, 8);
    const defs = el("defs", {}, svg);
    const lg = el("linearGradient", { id, x1: 0, y1: 0, x2: 0, y2: 1 }, defs);
    el("stop", { offset: "0%", "stop-color": color, "stop-opacity": .16 }, lg);
    el("stop", { offset: "100%", "stop-color": color, "stop-opacity": .02 }, lg);
    const max = Math.max(0, ...points.map(p => p.value));
    const sc = niceScale(max, 4);
    const n = points.length;
    const X = i => m.l + (n === 1 ? iw / 2 : (i * iw) / (n - 1));
    const Y = v => m.t + ih - (v / sc.max) * ih;
    // weekend bands
    if (opt.bands) {
      const bw = n > 1 ? iw / (n - 1) : iw;
      points.forEach((p, i) => { if (opt.bands(p)) el("rect", { x: X(i) - bw / 2, y: m.t, width: bw, height: ih, fill: "#F6EFE4", opacity: .7 }, svg); });
    }
    const grid = el("g", { class: "grid" }, svg);
    for (let v = 0; v <= sc.max + 1e-9; v += sc.step) {
      el("line", { x1: m.l, x2: W - m.r, y1: Y(v), y2: Y(v) }, grid);
      text(svg, m.l - 10, Y(v) + 4, (opt.yFmt || String)(v), { "text-anchor": "end" });
    }
    const every = Math.max(1, Math.ceil(n / Math.max(2, Math.floor(iw / 78))));
    points.forEach((p, i) => {
      if ((n - 1 - i) % every === 0) text(svg, X(i), H - 8, p.label, { "text-anchor": i === 0 && n > 1 ? "start" : (i === n - 1 && n > 1 ? "end" : "middle") });
    });
    if (!n) return;
    const line = points.map((p, i) => `${i ? "L" : "M"}${X(i).toFixed(1)},${Y(p.value).toFixed(1)}`).join("");
    el("path", { d: `${line}L${X(n - 1)},${Y(0)}L${X(0)},${Y(0)}Z`, fill: `url(#${id})` }, svg);
    el("path", { d: line, fill: "none", stroke: color, "stroke-width": 2, "stroke-linejoin": "round", "stroke-linecap": "round" }, svg);
    // peak + last labels (selective)
    let peak = 0; points.forEach((p, i) => { if (p.value > points[peak].value) peak = i; });
    const mark = (i, label) => {
      el("circle", { cx: X(i), cy: Y(points[i].value), r: 4.5, fill: color, stroke: "#FFFDF9", "stroke-width": 2 }, svg);
      if (label) {
        const anchor = X(i) > W - 90 ? "end" : X(i) < m.l + 60 ? "start" : "middle";
        text(svg, X(i), Y(points[i].value) - 10, label, { class: "lbl", "text-anchor": anchor });
      }
    };
    if (max > 0) mark(peak, "Peak " + (opt.labelFmt || opt.yFmt || String)(points[peak].value));
    if (n > 1 && peak !== n - 1) mark(n - 1, null);
    // hover layer: crosshair snaps to nearest point
    const xh = el("line", { class: "xhair", y1: m.t, y2: m.t + ih, x1: m.l, x2: m.l, visibility: "hidden" }, svg);
    const dot = el("circle", { r: 5, fill: color, stroke: "#FFFDF9", "stroke-width": 2, opacity: 0 }, svg);
    const hit = el("rect", { x: m.l - 10, y: 0, width: iw + 20, height: H, fill: "transparent" }, svg);
    hit.addEventListener("pointermove", (e) => {
      const r = svg.getBoundingClientRect();
      const px = ((e.clientX - r.left) / r.width) * W;
      const i = Math.max(0, Math.min(n - 1, Math.round(((px - m.l) / iw) * (n - 1))));
      const p = points[i];
      xh.setAttribute("x1", X(i)); xh.setAttribute("x2", X(i)); xh.setAttribute("visibility", "visible");
      dot.setAttribute("cx", X(i)); dot.setAttribute("cy", Y(p.value)); dot.setAttribute("opacity", 1);
      Tip.show(e, p.title || p.label, p.rows || [{ color, value: (opt.yFmt || String)(p.value) }]);
    });
    hit.addEventListener("pointerleave", () => { Tip.hide(); dot.setAttribute("opacity", 0); xh.setAttribute("visibility", "hidden"); });
  }

  // ------------------------------------------------------------------ column chart
  // bars: [{label, title, value, rows?}]
  function columnChart(host, bars, opt = {}) {
    host.replaceChildren();
    const W = Math.max(280, host.clientWidth), H = opt.height || 240;
    const m = { l: 52, r: 8, t: 24, b: 30 };
    const iw = W - m.l - m.r, ih = H - m.t - m.b;
    const color = opt.color || "#A3303D";
    const svg = el("svg", { viewBox: `0 0 ${W} ${H}`, height: H, role: "img", "aria-label": opt.ariaLabel || "chart" }, host);
    const max = Math.max(0, ...bars.map(b => b.value));
    const sc = niceScale(max, 4);
    const Y = v => m.t + ih - (v / sc.max) * ih;
    const grid = el("g", { class: "grid" }, svg);
    for (let v = 0; v <= sc.max + 1e-9; v += sc.step) {
      el("line", { x1: m.l, x2: W - m.r, y1: Y(v), y2: Y(v) }, grid);
      text(svg, m.l - 10, Y(v) + 4, (opt.yFmt || String)(v), { "text-anchor": "end" });
    }
    const band = iw / Math.max(1, bars.length);
    const bw = Math.min(24, band - 4);
    let peak = 0; bars.forEach((b, i) => { if (b.value > bars[peak].value) peak = i; });
    const every = Math.max(1, Math.ceil(bars.length / Math.max(2, Math.floor(iw / 46))));
    bars.forEach((b, i) => {
      const x = m.l + band * i + (band - bw) / 2;
      const h = Math.max(0, Y(0) - Y(b.value));
      const fill = (opt.colorFor && opt.colorFor(b, i)) || color;
      if (h > 0) el("path", { d: topRoundedBar(x, Y(b.value), bw, h, 4), fill, class: "bar" + (i === peak ? " pk" : "") }, svg);
      if (i % every === 0) text(svg, x + bw / 2, H - 8, b.label, { "text-anchor": "middle" });
      const hit = el("rect", { x: m.l + band * i, y: m.t, width: band, height: ih, fill: "transparent", tabindex: 0 }, svg);
      const show = (e) => Tip.show(e, b.title || b.label, b.rows || [{ color: fill, value: (opt.yFmt || String)(b.value) }]);
      hit.addEventListener("pointermove", show);
      hit.addEventListener("pointerleave", () => Tip.hide());
    });
    if (max > 0) {
      const x = m.l + band * peak + band / 2;
      text(svg, x, Y(bars[peak].value) - 8, (opt.labelFmt || opt.yFmt || String)(bars[peak].value), { class: "lbl", "text-anchor": "middle" });
    }
    if (opt.annotations) for (const a of opt.annotations) {
      const i0 = bars.findIndex(b => b.key === a.from), i1 = bars.findIndex(b => b.key === a.to);
      if (i0 < 0 || i1 < 0) continue;
      const x0 = m.l + band * i0 + 4, x1 = m.l + band * (i1 + 1) - 4;
      el("line", { x1: x0, x2: x1, y1: 8, y2: 8, stroke: "#E2D5C2", "stroke-width": 1 }, svg);
      text(svg, (x0 + x1) / 2, 4, a.label, { "text-anchor": "middle", style: "font-size:10px;font-weight:600;letter-spacing:.04em" });
    }
  }

  // ------------------------------------------------------------------ sparkline (hero)
  function sparkline(host, values, opt = {}) {
    host.replaceChildren();
    const W = Math.max(120, host.clientWidth), H = opt.height || 56;
    const svg = el("svg", { viewBox: `0 0 ${W} ${H}`, height: H, "aria-hidden": "true" }, host);
    if (values.length < 2) return;
    const max = Math.max(1, ...values), pad = 4;
    const X = i => pad + (i * (W - 2 * pad)) / (values.length - 1);
    const Y = v => H - pad - (v / max) * (H - 2 * pad);
    const d = values.map((v, i) => `${i ? "L" : "M"}${X(i).toFixed(1)},${Y(v).toFixed(1)}`).join("");
    el("path", { d: `${d}L${X(values.length - 1)},${H}L${X(0)},${H}Z`, fill: "#fff", opacity: .12 }, svg);
    el("path", { d, fill: "none", stroke: opt.color || "#F6C98A", "stroke-width": 2, "stroke-linejoin": "round", "stroke-linecap": "round" }, svg);
    el("circle", { cx: X(values.length - 1), cy: Y(values[values.length - 1]), r: 4, fill: "#F6C98A", stroke: "#6E1A26", "stroke-width": 2 }, svg);
  }

  window.Fmt = { inr, inrCompact, int, pct, dayLabel, hourLabel, parseDay, groupIN };
  window.Charts = { areaChart, columnChart, sparkline, Tip };
})();
