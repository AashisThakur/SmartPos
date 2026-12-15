/* Marwar POS — owner dashboard SPA (vanilla JS, no external dependencies). */
(function () {
  "use strict";
  const { inr, inrCompact, int, pct, dayLabel, hourLabel } = window.Fmt;
  const { areaChart, columnChart, sparkline, Tip } = window.Charts;
  const API = "/api/v1";
  const COLORS = { upi: "#A3303D", cash: "#E08A1E", card: "#1F7FC0", online: "#2F7D4F", series: "#A3303D" };
  const METHOD_NAMES = { upi: "UPI", cash: "Cash", card: "Card", online: "Paid online" };

  const state = {
    token: localStorage.getItem("marwar.token"),
    me: null,
    range: JSON.parse(localStorage.getItem("marwar.range") || "null") || { preset: "30d" },
    eodDate: null,
    bills: { q: "", status: "all", method: "", offset: 0, limit: 25 },
    audit: { device: "", action: "", offset: 0, limit: 50 },
    view: null,
    resizers: [],
  };

  // ------------------------------------------------------------------ DOM helpers
  function h(tag, attrs, ...kids) {
    const n = document.createElement(tag);
    for (const k in attrs || {}) {
      const v = attrs[k];
      if (v == null || v === false) continue;
      if (k === "class") n.className = v;
      else if (k === "html") n.innerHTML = v; // static, trusted markup only (icons)
      else if (k.startsWith("on")) n.addEventListener(k.slice(2), v);
      else if (k === "style" && typeof v === "object") Object.assign(n.style, v);
      else n.setAttribute(k, v === true ? "" : v);
    }
    for (const c of kids.flat(Infinity)) {
      if (c == null || c === false) continue;
      n.appendChild(c instanceof Node ? c : document.createTextNode(String(c)));
    }
    return n;
  }
  const $ = (s) => document.querySelector(s);
  const ICON = {
    bill: '<svg viewBox="0 0 24 24"><path d="M6 2h12v20l-3-2-3 2-3-2-3 2zM9 7h6M9 11h6M9 15h4"/></svg>',
    avg: '<svg viewBox="0 0 24 24"><path d="M4 19h16M7 15l4-4 3 3 5-6"/></svg>',
    people: '<svg viewBox="0 0 24 24"><circle cx="9" cy="8" r="3.2"/><path d="M3 20c0-3.3 2.7-5.5 6-5.5s6 2.2 6 5.5M16 4.5a3 3 0 0 1 0 6M18 14.5c2 .6 3 2.6 3 5.5"/></svg>',
    tag: '<svg viewBox="0 0 24 24"><path d="M3 12V4h8l10 10-8 8z"/><circle cx="7.5" cy="8.5" r="1.5"/></svg>',
    tax: '<svg viewBox="0 0 24 24"><path d="M5 19L19 5"/><circle cx="7" cy="7" r="2.5"/><circle cx="17" cy="17" r="2.5"/></svg>',
    x: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M9 9l6 6M15 9l-6 6"/></svg>',
    ok: '<svg viewBox="0 0 24 24"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg>',
    warn: '<svg viewBox="0 0 24 24"><path d="M12 3l10 18H2zM12 10v5M12 18v.5"/></svg>',
    shieldOk: '<svg viewBox="0 0 24 24"><path d="M12 2l8 4v6c0 5-3.5 8.5-8 10-4.5-1.5-8-5-8-10V6z"/><path d="M8.5 12l2.5 2.5 4.5-5"/></svg>',
    shieldBad: '<svg viewBox="0 0 24 24"><path d="M12 2l8 4v6c0 5-3.5 8.5-8 10-4.5-1.5-8-5-8-10V6z"/><path d="M12 8v5M12 16v.5"/></svg>',
    search: '<svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="7"/><path d="M20 20l-4-4"/></svg>',
  };
  const icon = (name) => h("i", { html: ICON[name] });

  // ------------------------------------------------------------------ dates (Asia/Kolkata)
  const istToday = () => new Date(Date.now() + 330 * 60000).toISOString().slice(0, 10);
  const addDays = (iso, n) => { const d = Fmt.parseDay(iso); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
  const daysBetween = (a, b) => Math.round((Fmt.parseDay(b) - Fmt.parseDay(a)) / 86400000);
  function resolveRange(r) {
    const t = istToday();
    switch (r.preset) {
      case "today": return { from: t, to: t };
      case "yesterday": return { from: addDays(t, -1), to: addDays(t, -1) };
      case "7d": return { from: addDays(t, -6), to: t };
      case "30d": return { from: addDays(t, -29), to: t };
      default: return { from: r.from || addDays(t, -29), to: r.to || t };
    }
  }
  function rangeLabel(from, to) {
    if (from === to) return dayLabel(from, true) + " " + from.slice(0, 4);
    return dayLabel(from) + " – " + dayLabel(to) + " " + to.slice(0, 4);
  }
  function timeIST(isoTs, withDate) {
    const d = new Date(new Date(isoTs).getTime() + 330 * 60000);
    const hh = d.getUTCHours(), mm = String(d.getUTCMinutes()).padStart(2, "0");
    const t = (hh % 12 === 0 ? 12 : hh % 12) + ":" + mm + (hh < 12 ? " am" : " pm");
    return withDate ? dayLabel(d.toISOString().slice(0, 10)) + ", " + t : t;
  }

  // ------------------------------------------------------------------ API
  async function api(path, params) {
    const url = new URL(API + path, location.origin);
    for (const k in params || {}) if (params[k] !== "" && params[k] != null) url.searchParams.set(k, params[k]);
    const res = await fetch(url, { headers: { Authorization: "Bearer " + state.token } });
    if (res.status === 401) { logout(); throw new Error("Session expired"); }
    if (!res.ok) throw new Error((await res.json().catch(() => ({}))).detail || res.statusText);
    return res.json();
  }

  // ------------------------------------------------------------------ auth
  function setSession(data) {
    state.token = data.token;
    localStorage.setItem("marwar.token", data.token);
  }
  function logout() {
    state.token = null; state.me = null;
    localStorage.removeItem("marwar.token");
    showLogin();
  }
  function showLogin() {
    $("#shell").hidden = true; $("#login").hidden = false;
    closeDrawer(true);
  }
  $("#login-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const f = new FormData(e.target);
    $("#login-error").textContent = "";
    try {
      const res = await fetch(API + "/auth/login", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ client_code: f.get("client_code"), user_name: f.get("user_name"), pin: f.get("pin") }),
      });
      if (!res.ok) throw new Error((await res.json().catch(() => ({}))).detail || "Sign in failed");
      setSession(await res.json());
      await boot();
    } catch (err) { $("#login-error").textContent = err.message; }
  });
  $("#logout").addEventListener("click", logout);

  async function boot() {
    const params = new URLSearchParams(location.search);
    if (params.get("demo") === "1" && !state.token) {
      const r = await fetch(API + "/dev/demo-login", { method: "POST" });
      if (r.ok) setSession(await r.json());
    }
    if (!state.token) return showLogin();
    try { state.me = await api("/me"); } catch (e) { return showLogin(); }
    const me = state.me;
    $("#login").hidden = true; $("#shell").hidden = false;
    $("#client-name").textContent = me.client.name;
    $("#user-name").textContent = me.user ? me.user.name : "—";
    $("#user-role").textContent = me.role;
    $("#avatar").textContent = (me.user ? me.user.name : "?").slice(0, 1).toUpperCase();
    state.eodDate = state.eodDate || addDays(istToday(), -1);
    route();
  }

  // ------------------------------------------------------------------ filters
  function syncRangeUI() {
    const r = resolveRange(state.range);
    document.querySelectorAll("#range-filter [data-preset]").forEach(b => b.classList.toggle("active", b.dataset.preset === state.range.preset));
    $("#date-from").value = r.from; $("#date-to").value = r.to;
    $("#date-from").max = $("#date-to").max = istToday();
    return r;
  }
  document.querySelectorAll("#range-filter [data-preset]").forEach(b => b.addEventListener("click", () => {
    state.range = { preset: b.dataset.preset };
    localStorage.setItem("marwar.range", JSON.stringify(state.range));
    state.bills.offset = 0; state.audit.offset = 0;
    route(true);
  }));
  ["#date-from", "#date-to"].forEach(s => $(s).addEventListener("change", () => {
    let from = $("#date-from").value, to = $("#date-to").value;
    if (!from || !to) return;
    if (from > to) [from, to] = [to, from];
    state.range = { preset: "custom", from, to };
    localStorage.setItem("marwar.range", JSON.stringify(state.range));
    state.bills.offset = 0; state.audit.offset = 0;
    route(true);
  }));
  $("#eod-date").addEventListener("change", () => { state.eodDate = $("#eod-date").value || state.eodDate; route(true); });
  $("#print-eod").addEventListener("click", () => window.print());

  // ------------------------------------------------------------------ router
  function parseHash() {
    const parts = (location.hash.replace(/^#\/?/, "") || "overview").split("/");
    return { view: parts[0] || "overview", id: parts[1] || null };
  }
  let lastKey = null;
  async function route(force) {
    if (!state.me) return;
    const { view, id } = parseHash();
    if (view === "eod" && id && /^\d{4}-\d{2}-\d{2}$/.test(id)) state.eodDate = id;
    const r = syncRangeUI();
    const key = JSON.stringify([view, r, view === "eod" ? state.eodDate : null]);
    document.querySelectorAll(".nav a").forEach(a => a.classList.toggle("active", a.dataset.view === view));
    $("#range-filter").hidden = view === "eod";
    $("#eod-filter").hidden = view !== "eod";
    if (force || key !== lastKey || view !== state.view) {
      lastKey = key; state.view = view;
      await renderView(view, r);
    }
    if (view === "bills" && id) openBill(id); else closeDrawer(true);
  }
  window.addEventListener("hashchange", () => route());

  const TITLES = { overview: "Overview", bills: "Bills", eod: "End of day", audit: "Audit log" };
  async function renderView(view, r) {
    const host = $("#view");
    $("#page-title").textContent = TITLES[view] || "Overview";
    const outlet = state.me.outlets[0];
    $("#page-sub").textContent = [state.me.client.name, outlet && outlet.name,
      view === "eod" ? dayLabel(state.eodDate, true) + " " + state.eodDate.slice(0, 4) : rangeLabel(r.from, r.to)].filter(Boolean).join(" · ");
    host.classList.add("loading");
    state.resizers = [];
    try {
      let node;
      if (view === "bills") node = await viewBills(r);
      else if (view === "eod") node = await viewEod();
      else if (view === "audit") node = await viewAudit(r);
      else node = await viewOverview(r);
      host.replaceChildren(...[].concat(node));
      state.resizers.forEach(fn => fn());
    } catch (e) {
      host.replaceChildren(h("div", { class: "card empty" }, "Could not load data: " + e.message));
    } finally { host.classList.remove("loading"); }
  }
  let rt;
  window.addEventListener("resize", () => { clearTimeout(rt); rt = setTimeout(() => state.resizers.forEach(fn => fn()), 120); });
  function chartHost(draw) {
    const n = h("div", { class: "chart" });
    state.resizers.push(() => { if (n.isConnected) draw(n); });
    return n;
  }

  // ------------------------------------------------------------------ overview
  function delta(cur, prev, { invert = false } = {}) {
    if (!prev) return h("span", { class: "delta flat" }, "new");
    const d = (cur - prev) / prev;
    if (Math.abs(d) < 0.005) return h("span", { class: "delta flat" }, "± 0%");
    const good = invert ? d < 0 : d > 0;
    return h("span", { class: "delta " + (good ? "up" : "down") }, (d > 0 ? "▲ " : "▼ ") + pct(Math.abs(d)));
  }
  function tile(iconName, label, value, foot, cls) {
    return h("div", { class: "card tile " + (cls || "") }, h("div", { class: "label" }, icon(iconName), label),
      h("div", { class: "value" }, value), h("div", { class: "foot" }, foot));
  }
  function card(title, sub, body, extra) {
    return h("section", { class: "card" }, h("div", { class: "card-head" }, h("div", {}, h("h3", {}, title), sub ? h("div", { class: "sub" }, sub) : null), extra || null), body);
  }
  function toggleable(chart, table) {
    // every chart has a table twin
    const wrap = h("div", {}, chart);
    let showing = false;
    const btn = h("button", { class: "link-btn", type: "button", onclick: () => {
      showing = !showing; wrap.replaceChildren(showing ? table : chart); btn.textContent = showing ? "Chart" : "Table";
      if (!showing) state.resizers.forEach(fn => fn());
    } }, "Table");
    return { wrap, btn };
  }
  function simpleTable(head, rows, numCols) {
    return h("div", { class: "table-wrap", style: { maxHeight: "260px", overflowY: "auto" } }, h("table", { class: "data" },
      h("thead", {}, h("tr", {}, head.map((t, i) => h("th", { class: numCols.includes(i) ? "num" : "" }, t)))),
      h("tbody", {}, rows.map(r => h("tr", {}, r.map((c, i) => h("td", { class: numCols.includes(i) ? "num" : "" }, c)))))));
  }

  async function viewOverview(r) {
    const s = await api("/reports/summary", { date_from: r.from, date_to: r.to });
    const k = s.kpis, pk = s.previous.kpis;
    const days = daysBetween(r.from, r.to) + 1;
    const prevLabel = days === 1 ? "vs previous day" : `vs previous ${days} days`;

    const spark = chartHost((n) => sparkline(n, days > 1 ? s.daily.map(d => d.net_sales_paise) : s.hourly.map(x => x.net_sales_paise)));
    const hero = h("section", { class: "card hero" },
      h("div", {},
        h("div", { class: "label" }, "Net sales · excl. GST"),
        h("div", { class: "value" }, inr(k.net_sales_paise, 0)),
        h("div", { style: { marginTop: "10px", display: "flex", gap: "8px", alignItems: "center", fontSize: "12px" } },
          delta(k.net_sales_paise, pk.net_sales_paise), h("span", { style: { opacity: .85 } }, prevLabel + " (" + inrCompact(pk.net_sales_paise) + ")"))),
      spark,
      h("div", { class: "meta" },
        h("span", {}, "Gross ", h("b", {}, inrCompact(k.gross_sales_paise))),
        h("span", {}, "GST ", h("b", {}, inrCompact(k.gst_paise))),
        h("span", {}, "Collected ", h("b", {}, inrCompact(k.total_paise)))));

    const discShare = k.gross_sales_paise ? k.discount_paise / k.gross_sales_paise : 0;
    const tiles = h("div", { class: "tiles" },
      tile("bill", "Bills", int(k.bills), [delta(k.bills, pk.bills), days > 1 ? int(k.bills / days) + " / day" : prevLabel]),
      tile("avg", "Avg bill value", inr(k.avg_bill_paise, 0), [delta(k.avg_bill_paise, pk.avg_bill_paise), "net of discount"]),
      tile("people", "Covers", int(k.covers), [delta(k.covers, pk.covers), inr(k.avg_per_cover_paise, 0) + " per cover"]),
      tile("tag", "Discounts", inr(k.discount_paise, 0), [int(k.discounted_bills) + " bills · " + pct(discShare) + " of gross"]),
      tile("tax", "GST collected", inr(k.gst_paise, 0), ["CGST " + inrCompact(k.cgst_paise) + " · SGST " + inrCompact(k.sgst_paise)]),
      tile("x", "Voided bills", int(k.void_count), [k.void_count ? inr(k.void_amount_paise, 0) + " · not counted in sales" : "none in this period"], k.void_count ? "warn" : ""));

    // main trend
    let trendCard;
    if (days > 1) {
      const pts = s.daily.map(d => {
        const dow = Fmt.parseDay(d.date).getUTCDay();
        return { label: dayLabel(d.date), title: dayLabel(d.date, true) + (d.date === istToday() ? " · today so far" : ""), value: d.net_sales_paise, weekend: dow === 0 || dow === 6,
          rows: [{ color: COLORS.series, value: inr(d.net_sales_paise, 0), label: "net sales" }, { value: int(d.bills), label: "bills" }] };
      });
      const chart = chartHost((n) => areaChart(n, pts, { height: 300, yFmt: inrCompact, bands: p => p.weekend, ariaLabel: "Daily net sales" }));
      const tbl = simpleTable(["Date", "Bills", "Net sales", "Incl. GST"], s.daily.slice().reverse().map(d => [dayLabel(d.date, true), int(d.bills), inr(d.net_sales_paise), inr(d.total_paise)]), [1, 2, 3]);
      const t = toggleable(chart, tbl);
      trendCard = card("Daily sales", "Net sales per day · shaded columns are weekends", t.wrap, t.btn);
    } else {
      const hrs = trimHours(s.hourly);
      const pts = hrs.map(x => ({ label: hourLabel(x.hour), title: hourLabel(x.hour) + " – " + hourLabel((x.hour + 1) % 24), value: x.net_sales_paise,
        rows: [{ color: COLORS.series, value: inr(x.net_sales_paise, 0), label: "net sales" }, { value: int(x.bills), label: "bills" }] }));
      const chart = chartHost((n) => areaChart(n, pts, { height: 270, yFmt: inrCompact, ariaLabel: "Sales through the day" }));
      const t = toggleable(chart, simpleTable(["Hour", "Bills", "Net sales"], hrs.map(x => [hourLabel(x.hour), int(x.bills), inr(x.net_sales_paise)]), [1, 2]));
      trendCard = card("Sales through the day", "Net sales per hour", t.wrap, t.btn);
    }

    // payments
    const payTotal = s.payments.reduce((a, p) => a + p.amount_paise, 0);
    const seg = h("div", { class: "segbar", role: "img", "aria-label": "Payment split" },
      s.payments.filter(p => p.amount_paise > 0).map(p => {
        const share = p.amount_paise / payTotal;
        const blk = h("div", { style: { flexGrow: String(p.amount_paise), background: COLORS[p.method] } }, share > 0.12 ? pct(share, 0) : "");
        blk.addEventListener("pointermove", (e) => Tip.show(e, METHOD_NAMES[p.method], [{ color: COLORS[p.method], value: inr(p.amount_paise, 0), label: pct(share) }]));
        blk.addEventListener("pointerleave", () => Tip.hide());
        return blk;
      }));
    const legend = h("div", { class: "legend" }, s.payments.map(p => h("div", { class: "legend-row" },
      h("span", { class: "sw", style: { background: COLORS[p.method] } }),
      h("span", { class: "lname" }, METHOD_NAMES[p.method], h("small", {}, int(p.count) + " payments")),
      h("span", { class: "lval" }, inr(p.amount_paise, 0), h("small", {}, payTotal ? pct(p.amount_paise / payTotal) : "—")))));
    const ot = {}; s.order_types.forEach(o => { ot[o.order_type] = o; });
    const otTotal = (ot.dine_in ? ot.dine_in.net_sales_paise : 0) + (ot.takeaway ? ot.takeaway.net_sales_paise : 0);
    const orderTypes = h("div", { style: { marginTop: "20px", paddingTop: "16px", borderTop: "1px solid var(--line)" } },
      h("div", { class: "card-head", style: { marginBottom: "10px" } }, h("h3", {}, "Dine-in vs takeaway")),
      h("div", { class: "hbars" }, ["dine_in", "takeaway"].map(t => {
        const o = ot[t] || { bills: 0, net_sales_paise: 0 };
        const share = otTotal ? o.net_sales_paise / otTotal : 0;
        return h("div", { class: "hbar" },
          h("span", { class: "name" }, t === "dine_in" ? "Dine-in" : "Takeaway", h("small", {}, int(o.bills) + " bills")),
          h("div", { class: "track" }, h("div", { class: "fill", style: { width: (share * 100).toFixed(1) + "%" } })),
          h("span", { class: "val" }, h("small", {}, inrCompact(o.net_sales_paise)), " ", pct(share, 0)));
      })));
    const payCard = card("Payment methods", "Collected on valid bills", h("div", {}, seg, legend, orderTypes));

    // by hour
    const hrs = trimHours(s.hourly);
    const hourBars = hrs.map(x => ({ key: x.hour, label: x.hour % 12 === 0 ? (x.hour === 12 ? "12p" : "12a") : (x.hour % 12) + (x.hour < 12 ? "a" : "p"),
      title: hourLabel(x.hour) + " – " + hourLabel((x.hour + 1) % 24), value: days > 1 ? x.net_sales_paise / days : x.net_sales_paise,
      rows: [{ color: COLORS.series, value: inr(days > 1 ? x.net_sales_paise / days : x.net_sales_paise, 0), label: days > 1 ? "avg / day" : "net sales" }, { value: int(x.bills), label: "bills in period" }] }));
    const hourChart = chartHost((n) => columnChart(n, hourBars, { height: 250, yFmt: inrCompact, ariaLabel: "Sales by hour",
      annotations: [{ from: 12, to: 15, label: "LUNCH" }, { from: 19, to: 22, label: "DINNER" }] }));
    const ht = toggleable(hourChart, simpleTable(["Hour", "Bills", "Net sales", days > 1 ? "Avg / day" : ""], hrs.map(x => [hourLabel(x.hour), int(x.bills), inr(x.net_sales_paise), days > 1 ? inr(x.net_sales_paise / days) : ""]), [1, 2, 3]));
    const hourCard = card("Sales by hour of day", days > 1 ? "Average net sales per day, IST" : "Net sales, IST", ht.wrap, ht.btn);

    // categories
    const catTotal = s.categories.reduce((a, c) => a + c.net_sales_paise, 0) || 1;
    const catMax = Math.max(1, ...s.categories.map(c => c.net_sales_paise));
    const cats = h("div", { class: "hbars" }, s.categories.map(c => h("div", { class: "hbar" },
      h("span", { class: "name", title: c.name }, c.name, h("small", {}, int(c.qty) + " sold")),
      h("div", { class: "track" }, h("div", { class: "fill", style: { width: (100 * c.net_sales_paise / catMax).toFixed(1) + "%" } })),
      h("span", { class: "val" }, h("small", {}, inrCompact(c.net_sales_paise)), " ", pct(c.net_sales_paise / catTotal)))));
    const catCard = card("Sales by category", "Share of net sales", s.categories.length ? cats : h("p", { class: "empty" }, "No sales"));

    // top items
    const top = s.top_items.slice(0, 8);
    const itMax = Math.max(1, ...top.map(i => i.net_sales_paise));
    const items = h("div", { class: "hbars" }, top.map((it, i) => h("div", { class: "hbar" },
      h("span", { class: "name", title: it.name }, h("span", { class: "rank" }, i + 1), h("span", { class: "veg" + (it.is_veg === false ? " non" : ""), title: it.is_veg === false ? "Non-veg" : "Veg" }), it.name, h("small", {}, int(it.qty) + " sold")),
      h("div", { class: "track" }, h("div", { class: "fill", style: { width: (100 * it.net_sales_paise / itMax).toFixed(1) + "%" } })),
      h("span", { class: "val" }, inr(it.net_sales_paise, 0)))));
    const itemsCard = card("Top items", "By net revenue (excl. GST)", s.top_items.length ? items : h("p", { class: "empty" }, "No sales"));

    // staff
    const staffTotal = s.staff.reduce((a, x) => a + x.net_sales_paise, 0) || 1;
    const staff = h("div", { class: "table-wrap" }, h("table", { class: "data" },
      h("thead", {}, h("tr", {}, h("th", {}, "Billed by"), h("th", { class: "num" }, "Bills"), h("th", { class: "num" }, "Net sales"),
        h("th", { class: "num" }, "Avg bill"), h("th", { class: "num" }, "Discounts"), h("th", { class: "num" }, "Share"))),
      h("tbody", {}, s.staff.map(x => h("tr", {},
        h("td", {}, h("div", { class: "staff-cell" }, h("span", { class: "avatar" }, x.name.slice(0, 1)), h("div", {}, h("strong", {}, x.name), h("small", {}, x.role || "")))),
        h("td", { class: "num" }, int(x.bills)), h("td", { class: "num" }, inr(x.net_sales_paise, 0)),
        h("td", { class: "num" }, inr(x.avg_bill_paise, 0)),
        h("td", { class: "num" }, x.discount_paise ? inr(x.discount_paise, 0) : "—", x.discounted_bills ? h("div", { class: "muted small" }, x.discounted_bills + " bills") : null),
        h("td", { class: "num" }, h("div", { class: "share" }, h("div", { class: "mini" }, h("div", { style: { width: (100 * x.net_sales_paise / staffTotal).toFixed(1) + "%" } })), pct(x.net_sales_paise / staffTotal, 0))))))));
    const staffCard = card("Staff performance", "Bills raised per cashier / manager", s.staff.length ? staff : h("p", { class: "empty" }, "No bills"));

    return [
      h("div", { class: "grid g-hero" }, hero, tiles),
      h("div", { class: "grid g-2-1" }, trendCard, payCard),
      h("div", { class: "grid g-1-1" }, hourCard, staffCard),
      h("div", { class: "grid g-1-1" }, itemsCard, catCard),
    ];
  }
  function trimHours(hourly) {
    let lo = hourly.findIndex(x => x.bills > 0), hi = hourly.length - 1 - hourly.slice().reverse().findIndex(x => x.bills > 0);
    if (lo < 0) { lo = 8; hi = 23; }
    lo = Math.min(lo, 8); hi = Math.max(hi, 23);
    return hourly.slice(lo, hi + 1);
  }

  // ------------------------------------------------------------------ bills
  async function viewBills(r) {
    const b = state.bills;
    const data = await api("/reports/bills", { date_from: r.from, date_to: r.to, q: b.q, status: b.status, method: b.method, limit: b.limit, offset: b.offset });
    let deb;
    const search = h("input", { type: "search", placeholder: "Search bill no. or table…", value: b.q, oninput: (e) => {
      clearTimeout(deb); deb = setTimeout(() => { b.q = e.target.value; b.offset = 0; reloadBills(); }, 300);
    } });
    const sel = (opts, val, on) => h("select", { onchange: (e) => { on(e.target.value); b.offset = 0; reloadBills(); } },
      opts.map(([v, t]) => h("option", { value: v, selected: v === val }, t)));
    const toolbar = h("div", { class: "toolbar" },
      h("div", { class: "search", html: ICON.search }, search),
      sel([["all", "All bills"], ["valid", "Valid only"], ["discounted", "Discounted"], ["void", "Voided"]], b.status, v => { b.status = v; }),
      sel([["", "Any payment"], ["upi", "UPI"], ["cash", "Cash"], ["card", "Card"], ["online", "Paid online"]], b.method, v => { b.method = v; }),
      h("div", { class: "summary-strip" },
        h("div", {}, h("b", {}, int(data.total)), "bills"),
        h("div", {}, h("b", {}, inr(data.sum_net_sales_paise, 0)), "net sales"),
        h("div", {}, h("b", {}, inr(data.sum_total_paise, 0)), "incl. GST")));
    const rows = data.bills.map(x => h("tr", { class: "click" + (x.is_void ? " void" : ""), onclick: () => { location.hash = "#/bills/" + x.id; } },
      h("td", {}, h("span", { class: "mono" }, x.bill_number)),
      h("td", {}, timeIST(x.created_at, true)),
      h("td", {}, x.order_type === "takeaway" ? h("span", { class: "badge neutral" }, "Takeaway") : h("span", {}, x.table_name || "—", x.covers ? h("span", { class: "muted" }, " · " + x.covers + " pax") : null)),
      h("td", {}, x.created_by_name || "—"),
      h("td", { class: "num" }, int(x.line_count)),
      h("td", {}, x.methods ? h("span", { class: "pm" }, x.methods.split("+").map(m => h("span", {}, METHOD_NAMES[m] || m))) : h("span", { class: "muted" }, "—")),
      h("td", { class: "num amt" }, h("strong", {}, inr(x.total_paise))),
      h("td", {}, x.is_void ? h("span", { class: "badge void", html: ICON.x + "Void" }) : x.discount_paise > 0 ? h("span", { class: "badge disc" }, "Disc " + inr(x.discount_paise, 0)) : h("span", { class: "badge ok", html: ICON.ok + "Paid" }))));
    const table = h("div", { class: "table-wrap" }, h("table", { class: "data" },
      h("thead", {}, h("tr", {}, ["Bill no.", "Date & time", "Table", "Billed by", "Items", "Payment", "Total", "Status"].map((t, i) => h("th", { class: [4, 6].includes(i) ? "num" : "" }, t)))),
      h("tbody", {}, rows.length ? rows : h("tr", {}, h("td", { colspan: 8, class: "empty" }, "No bills match these filters")))));
    const from = data.total ? b.offset + 1 : 0, to = Math.min(b.offset + b.limit, data.total);
    const pager = h("div", { class: "pager" }, h("span", {}, `Showing ${int(from)}–${int(to)} of ${int(data.total)}`),
      h("div", { class: "btns" },
        h("button", { class: "btn", disabled: b.offset === 0, onclick: () => { b.offset = Math.max(0, b.offset - b.limit); reloadBills(); } }, "← Newer"),
        h("button", { class: "btn", disabled: to >= data.total, onclick: () => { b.offset += b.limit; reloadBills(); } }, "Older →")));
    return h("section", { class: "card" }, toolbar, h("div", { style: { height: "14px" } }), table, pager);
  }
  async function reloadBills() {
    const host = $("#view"); const focusSearch = document.activeElement && document.activeElement.type === "search";
    host.classList.add("loading");
    try {
      host.replaceChildren(await viewBills(resolveRange(state.range)));
      if (focusSearch) { const s = host.querySelector("input[type=search]"); s.focus(); s.setSelectionRange(s.value.length, s.value.length); }
    } finally { host.classList.remove("loading"); }
  }

  // ------------------------------------------------------------------ bill drawer
  let drawerId = null;
  async function openBill(id) {
    if (drawerId === id) return;
    drawerId = id;
    const dr = $("#drawer");
    dr.replaceChildren(h("div", { class: "drawer-body" }, h("p", { class: "muted" }, "Loading bill…")));
    $("#drawer-backdrop").hidden = false; dr.classList.add("open"); dr.setAttribute("aria-hidden", "false");
    let d;
    try { d = await api("/reports/bills/" + id); } catch (e) { dr.replaceChildren(h("div", { class: "drawer-body" }, "Could not load bill: " + e.message)); return; }
    if (drawerId !== id) return;
    const b = d.bill;
    const disc = b.discount_kind === "percent" ? (b.discount_value / 100) + "%" : b.discount_kind === "flat" ? "flat" : "";
    dr.replaceChildren(
      h("div", { class: "drawer-head" },
        h("div", { class: "row" }, h("div", {}, h("h2", { class: "mono", style: { fontSize: "17px" } }, b.bill_number),
          h("p", {}, timeIST(b.created_at, true), " · ", b.order_type === "takeaway" ? "Takeaway" : "Table " + (b.table_name || "—"), b.covers ? " · " + b.covers + " pax" : "")),
          h("button", { class: "close", "aria-label": "Close", onclick: () => { location.hash = "#/bills"; } }, "×")),
        h("div", { class: "total", style: b.is_void ? { textDecoration: "line-through", opacity: .7 } : {} }, inr(b.total_paise)),
        h("p", {}, "Billed by " + (b.created_by_name || "—") + " on " + (b.device_name || "device"))),
      h("div", { class: "drawer-body" },
        d.void ? h("div", { class: "void-banner" }, h("strong", { html: ICON.warn + "<span>Voided bill — excluded from sales</span>" }),
          h("span", {}, "Reason: " + d.void.reason), h("span", {}, `Voided by ${d.void.voided_by || "—"} · approved by ${d.void.approved_by || "—"} · ${timeIST(d.void.created_at, true)}`)) : null,
        h("div", {}, h("h4", {}, "Items"), h("table", { class: "data" },
          h("thead", {}, h("tr", {}, h("th", {}, "Item"), h("th", { class: "num" }, "Qty"), h("th", { class: "num" }, "Rate"), h("th", { class: "num" }, "Amount"))),
          h("tbody", {}, d.lines.map(l => h("tr", {}, h("td", {}, l.item_name, l.discount_paise ? h("div", { class: "muted small" }, "− " + inr(l.discount_paise) + " discount") : null),
            h("td", { class: "num" }, l.qty), h("td", { class: "num" }, inr(l.unit_price_paise)), h("td", { class: "num" }, inr(l.gross_paise))))))),
        h("div", {}, h("h4", {}, "Bill summary"), h("dl", { class: "kv" },
          h("dt", {}, "Subtotal"), h("dd", {}, inr(b.subtotal_paise)),
          b.discount_paise ? [h("dt", {}, `Discount ${disc}`, h("div", { class: "muted small" }, (b.discount_reason || "") + (b.discount_approved_by_name ? " · approved by " + b.discount_approved_by_name : ""))), h("dd", {}, "− " + inr(b.discount_paise))] : null,
          h("dt", {}, "Taxable value"), h("dd", {}, inr(b.taxable_paise)),
          h("dt", {}, "CGST"), h("dd", {}, inr(b.cgst_paise)),
          h("dt", {}, "SGST"), h("dd", {}, inr(b.sgst_paise)),
          h("dt", {}, "Round off"), h("dd", {}, (b.round_off_paise >= 0 ? "+ " : "− ") + inr(Math.abs(b.round_off_paise))),
          h("dt", { class: "strong" }, "Total"), h("dd", { class: "strong" }, inr(b.total_paise)))),
        h("div", {}, h("h4", {}, "Payments"), d.payments.length ? h("dl", { class: "kv" }, d.payments.map(p => [
          h("dt", {}, h("span", { class: "pm" }, h("span", {}, METHOD_NAMES[p.method])), " ", h("span", { class: "muted small" }, (p.reference || "") + " · " + timeIST(p.created_at))),
          h("dd", {}, inr(p.amount_paise))])) : h("p", { class: "muted" }, b.is_void ? "No payment (voided before settlement)" : "Unpaid")),
        d.audit.length ? h("div", {}, h("h4", {}, "Audit trail"), h("ul", { class: "timeline" }, d.audit.map(a => h("li", {}, h("div", {},
          h("span", { class: "action-pill" }, a.action), " ", h("span", { class: "muted" }, (a.user_name || "") + " · " + timeIST(a.created_at)),
          h("div", { class: "hash" }, "hash " + a.hash.slice(0, 16) + "…")))))) : null,
        h("p", { class: "muted small" }, (b.outlet_name || "") + (b.outlet_gstin ? " · GSTIN " + b.outlet_gstin : ""))));
  }
  function closeDrawer(silent) {
    drawerId = null;
    const dr = $("#drawer"); if (!dr) return;
    dr.classList.remove("open"); dr.setAttribute("aria-hidden", "true");
    $("#drawer-backdrop").hidden = true;
  }
  $("#drawer-backdrop").addEventListener("click", () => { location.hash = "#/bills"; });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape" && drawerId) location.hash = "#/bills"; });

  // ------------------------------------------------------------------ EOD
  async function viewEod() {
    $("#eod-date").value = state.eodDate; $("#eod-date").max = istToday();
    const e = await api("/reports/eod", { date: state.eodDate });
    const k = e.kpis, o = e.outlets[0] || {}, br = e.bill_range;
    const tbl = (head, rows, num, foot) => h("table", { class: "data" },
      h("thead", {}, h("tr", {}, head.map((t, i) => h("th", { class: num.includes(i) ? "num" : "" }, t)))),
      h("tbody", {}, rows.length ? rows.map(r => h("tr", {}, r.map((c, i) => h("td", { class: num.includes(i) ? "num" : "" }, c)))) : h("tr", {}, h("td", { colspan: head.length, class: "muted" }, "None"))),
      foot ? h("tfoot", {}, h("tr", {}, foot.map((c, i) => h("td", { class: num.includes(i) ? "num" : "" }, c)))) : null);
    const kv = (pairs) => h("dl", { class: "kv" }, pairs.map(([a, b, strong]) => [h("dt", { class: strong ? "strong" : "" }, a), h("dd", { class: strong ? "strong" : "" }, b)]));
    const payTotal = e.payments.reduce((a, p) => a + p.amount_paise, 0);
    return h("section", { class: "card zreport" },
      h("div", { class: "z-head" },
        h("div", {}, h("h2", {}, e.client.name), h("div", {}, o.name || ""), h("div", { class: "muted" }, o.address || ""),
          h("div", { class: "muted" }, (o.gstin ? "GSTIN " + o.gstin : "") + (o.phone ? " · " + o.phone : ""))),
        h("div", { class: "z-title" }, h("strong", {}, "Z-REPORT"), h("div", {}, "Business date ", h("b", {}, dayLabel(e.date, true) + " " + e.date.slice(0, 4))),
          h("div", { class: "muted" }, "Timezone Asia/Kolkata"))),
      h("div", { class: "z-big" },
        h("div", {}, h("span", {}, "Net sales"), h("b", {}, inr(k.net_sales_paise))),
        h("div", {}, h("span", {}, "GST"), h("b", {}, inr(k.gst_paise))),
        h("div", {}, h("span", {}, "Grand total"), h("b", {}, inr(k.total_paise))),
        h("div", {}, h("span", {}, "Bills · covers"), h("b", {}, int(k.bills) + " · " + int(k.covers)))),
      h("div", { class: "z-grid" },
        h("div", { class: "z-sec" }, h("h3", {}, "Bill range"), kv([
          ["First bill", br.first_bill_number ? h("span", { class: "mono" }, br.first_bill_number) : "—"],
          ["Last bill", br.last_bill_number ? h("span", { class: "mono" }, br.last_bill_number) : "—"],
          ["Bills issued", int(br.all_bills)],
          ["Valid / voided", int(k.bills) + " / " + int(k.void_count)],
          ["First / last at", br.first_bill_at ? timeIST(br.first_bill_at) + " – " + timeIST(br.last_bill_at) : "—"]])),
        h("div", { class: "z-sec" }, h("h3", {}, "Sales summary"), kv([
          ["Gross sales", inr(k.gross_sales_paise)], ["Discounts", "− " + inr(k.discount_paise)], ["Net sales (taxable)", inr(k.net_sales_paise)],
          ["CGST", inr(k.cgst_paise)], ["SGST", inr(k.sgst_paise)], ["Round off", inr(k.round_off_paise)], ["Grand total", inr(k.total_paise), true]])),
        h("div", { class: "z-sec" }, h("h3", {}, "Tax summary"), tbl(["Rate", "Taxable", "CGST", "SGST", "Total tax"],
          e.tax_rates.map(t => [(t.tax_rate_bp / 100) + "%", inr(t.taxable_paise), inr(t.cgst_paise), inr(t.sgst_paise), inr(t.tax_paise)]), [1, 2, 3, 4])),
        h("div", { class: "z-sec" }, h("h3", {}, "Payment summary"), tbl(["Method", "Count", "Amount"],
          e.payments.map(p => [METHOD_NAMES[p.method], int(p.count), inr(p.amount_paise)]), [1, 2], ["Total", int(e.payments.reduce((a, p) => a + p.count, 0)), inr(payTotal)])),
        h("div", { class: "z-sec" }, h("h3", {}, "Order types"), tbl(["Type", "Bills", "Net", "Total"],
          e.order_types.map(t => [t.order_type === "dine_in" ? "Dine-in" : "Takeaway", int(t.bills), inr(t.net_sales_paise), inr(t.total_paise)]), [1, 2, 3])),
        h("div", { class: "z-sec" }, h("h3", {}, "Staff"), tbl(["Billed by", "Bills", "Net sales"], e.staff.map(s => [s.name, int(s.bills), inr(s.net_sales_paise)]), [1, 2])),
        h("div", { class: "z-sec full" }, h("h3", {}, `Voids (${e.voids.length})`), tbl(["Bill", "Time", "Amount", "Reason", "Voided by", "Approved by"],
          e.voids.map(v => [h("span", { class: "mono" }, v.bill_number), timeIST(v.voided_at), inr(v.total_paise), v.reason, v.voided_by || "—", v.approved_by || "—"]), [2])),
        h("div", { class: "z-sec full" }, h("h3", {}, `Discounts (${e.discounts.length})`), tbl(["Bill", "Time", "Type", "Amount", "Reason", "Approved by"],
          e.discounts.map(d => [h("span", { class: "mono" }, d.bill_number), timeIST(d.created_at), d.discount_kind === "percent" ? (d.discount_value / 100) + "%" : "Flat " + inr(d.discount_value, 0), inr(d.discount_paise), d.reason || "—", d.approved_by || "—"]), [3],
          e.discounts.length ? ["Total", "", "", inr(e.discounts.reduce((a, d) => a + d.discount_paise, 0)), "", ""] : null)),
        h("div", { class: "z-sec full" }, h("h3", {}, "Item sales"), tbl(["Item", "Category", "Qty", "Net sales"],
          e.items.map(i => [i.name, i.category || "—", int(i.qty), inr(i.net_sales_paise)]), [2, 3],
          ["Total", "", int(e.items.reduce((a, i) => a + i.qty, 0)), inr(e.items.reduce((a, i) => a + i.net_sales_paise, 0))]))),
      h("div", { class: "z-foot" }, h("span", {}, "Generated " + timeIST(new Date().toISOString(), true) + " by " + (state.me.user ? state.me.user.name : "")),
        h("span", {}, "Voided bills are listed but excluded from all totals.")));
  }

  // ------------------------------------------------------------------ audit
  async function viewAudit(r) {
    const a = state.audit;
    const [ver, log] = await Promise.all([
      api("/audit/verify"),
      api("/audit/log", { date_from: r.from, date_to: r.to, device_id: a.device, action: a.action, limit: a.limit, offset: a.offset }),
    ]);
    const chains = h("div", { class: "chain-cards" }, ver.devices.map(d => h("section", { class: "card chain " + (d.ok ? "ok" : "bad") },
      h("div", { class: "shield", html: d.ok ? ICON.shieldOk : ICON.shieldBad }),
      h("div", {},
        h("h3", {}, d.device_name, d.ok ? h("span", { class: "badge ok", html: ICON.ok + "Chain intact" }) : h("span", { class: "badge void", html: ICON.x + "Chain broken" })),
        d.ok ? h("p", {}, int(d.verified) + " entries verified from GENESIS")
          : h("p", {}, `Broken at entry #${d.broken_at.index + 1} (${d.broken_at.action}, ${timeIST(d.broken_at.created_at, true)}): ${d.broken_at.reason}`),
        d.head_hash ? h("div", { class: "hash", title: d.head_hash }, "head " + d.head_hash.slice(0, 24) + "…") : null))));
    const sel = (opts, val, on) => h("select", { onchange: (e) => { on(e.target.value); a.offset = 0; route(true); } },
      opts.map(([v, t]) => h("option", { value: v, selected: v === val }, t)));
    const toolbar = h("div", { class: "toolbar" },
      sel([["", "All devices"]].concat(state.me.devices.map(d => [d.id, d.name])), a.device, v => { a.device = v; }),
      sel([["", "All actions"]].concat(log.actions.map(x => [x.action, `${x.action} (${x.n})`])), a.action, v => { a.action = v; }),
      h("div", { class: "summary-strip" }, h("div", {}, h("b", {}, int(log.total)), "entries in range")));
    const summarize = (j) => {
      if (!j) return "";
      try {
        const o = JSON.parse(j);
        return Object.entries(o).filter(([k, v]) => !/_id$/.test(k) && v !== null)
          .map(([k, v]) => `${k.replace(/_paise$/, "").replace(/_/g, " ")}: ${typeof v === "number" && /paise/.test(k) ? inr(v) : v}`).join(" · ");
      } catch (e) { return j; }
    };
    const rows = log.entries.map(x => h("tr", {},
      h("td", {}, timeIST(x.created_at, true)),
      h("td", {}, x.device_name || "—"),
      h("td", {}, x.user_name || "—"),
      h("td", {}, h("span", { class: "action-pill" }, x.action)),
      h("td", {}, h("div", { class: "json", title: x.after_json || "" }, summarize(x.after_json))),
      h("td", {}, h("div", { class: "hash", title: x.prev_hash + " → " + x.hash }, x.prev_hash.slice(0, 8) + " → " + x.hash.slice(0, 8)))));
    const from = log.total ? a.offset + 1 : 0, to = Math.min(a.offset + a.limit, log.total);
    return [
      h("div", {}, chains),
      h("section", { class: "card" },
        h("div", { class: "card-head" }, h("div", {}, h("h3", {}, "Activity log"), h("div", { class: "sub" }, "Append-only · each entry is hash-chained to the previous one on the same device"))),
        toolbar, h("div", { style: { height: "12px" } }),
        h("div", { class: "table-wrap" }, h("table", { class: "data" },
          h("thead", {}, h("tr", {}, ["Time", "Device", "User", "Action", "Details", "Hash link"].map(t => h("th", {}, t)))),
          h("tbody", {}, rows.length ? rows : h("tr", {}, h("td", { colspan: 6, class: "empty" }, "No audit entries in this range"))))),
        h("div", { class: "pager" }, h("span", {}, `Showing ${int(from)}–${int(to)} of ${int(log.total)}`),
          h("div", { class: "btns" },
            h("button", { class: "btn", disabled: a.offset === 0, onclick: () => { a.offset = Math.max(0, a.offset - a.limit); route(true); } }, "← Newer"),
            h("button", { class: "btn", disabled: to >= log.total, onclick: () => { a.offset += a.limit; route(true); } }, "Older →")))),
    ];
  }

  boot();
})();
