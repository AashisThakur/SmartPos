// Restaurants admin: create restaurants and hand over their counter links.
(() => {
  const $ = (s) => document.querySelector(s);
  const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const KEY = 'marwar_admin_key';
  let clients = [];

  async function api(path, opts = {}) {
    const r = await fetch('/api/v1/admin' + path, {
      ...opts,
      headers: { 'Content-Type': 'application/json', 'X-Admin-Key': sessionStorage.getItem(KEY) || '', ...(opts.headers || {}) },
    });
    const body = await r.json().catch(() => ({}));
    if (!r.ok) {
      const d = body.detail;
      const err = new Error(Array.isArray(d) ? 'Please check the form' : (d && typeof d === 'object') ? d.message : d || r.statusText);
      err.status = r.status;
      err.field = body.detail && body.detail.field;
      throw err;
    }
    return body;
  }

  const counterLink = (c, key) => `${location.origin}/pos/?client=${encodeURIComponent(c.code)}&key=${encodeURIComponent(key)}`;

  function ago(iso) {
    if (!iso) return '<span class="muted">never</span>';
    const m = Math.round((Date.now() - new Date(iso)) / 60000);
    if (m < 2) return 'just now';
    if (m < 60) return `${m} min ago`;
    if (m < 48 * 60) return `${Math.round(m / 60)} h ago`;
    return `${Math.round(m / 1440)} days ago`;
  }

  function showLock(msg = '') {
    $('#main').hidden = true;
    $('#lock').hidden = false;
    $('#key-error').textContent = msg;
    $('#key').focus();
  }

  async function load() {
    try {
      clients = (await api('/clients')).clients;
    } catch (e) {
      sessionStorage.removeItem(KEY);
      showLock(e.status === 404 ? 'The admin page is switched off: set MARWAR_ADMIN_KEY on the server (at least 12 characters).' : e.message);
      return;
    }
    $('#lock').hidden = true;
    $('#main').hidden = false;
    $('#count').textContent = `${clients.length} total`;
    $('#rows').innerHTML = clients.length ? clients.map((c, i) => `
      <tr>
        <td><strong>${esc(c.name)}</strong><div class="muted small">since ${new Date(c.created_at).toLocaleDateString('en-IN', { day: 'numeric', month: 'short', year: 'numeric' })}</div></td>
        <td class="mono">${esc(c.code)}</td>
        <td class="num">${c.staff}</td><td class="num">${c.dishes}</td><td class="num">${c.tables}</td>
        <td class="num">${c.devices}</td><td class="num">${c.bills}</td>
        <td>${ago(c.last_seen_at)}</td>
        <td style="white-space:nowrap">
          <button class="link-btn" data-act="link" data-i="${i}">Counter link</button>
          <button class="link-btn" data-act="rotate" data-i="${i}">New key</button>
        </td>
      </tr>`).join('') : '<tr><td colspan="9" class="empty">No restaurants yet.</td></tr>';
  }

  function handover(c, key, owner) {
    const link = counterLink(c, key);
    const dash = `${location.origin}/`;
    const msg = [
      `Welcome to Marwar POS, ${c.name}!`,
      '',
      `Counter app (open on each counter tablet or PC): ${link}`,
      `Owner dashboard: ${dash}`,
      `Restaurant code: ${c.code}`,
      owner ? `Owner sign-in: ${owner} with the PIN you chose` : null,
      '',
      'First steps: sign in on the counter as the owner, then add your menu (Menu > Import from Excel), your tables (Tables > Manage tables) and your staff (Staff).',
      'Keep the counter link private: anyone with it can connect a counter to your restaurant.',
    ].filter((x) => x !== null).join('\n');
    const row = (label, value) => `<div class="copyrow"><span class="muted">${label}</span><code>${esc(value)}</code><button class="btn" data-copy="${esc(value)}">Copy</button></div>`;
    $('#handover').innerHTML = `
      <h3>${esc(c.name)}: ready to hand over</h3>
      ${row('Counter link', link)}
      ${row('Restaurant code', c.code)}
      ${row('Counter key', key)}
      ${row('Owner dashboard', dash)}
      ${owner ? `<div class="copyrow"><span class="muted">Owner</span><code>${esc(owner)} · PIN as entered</code><span></span></div>` : ''}
      <div><button class="btn btn-primary" data-copy="${esc(msg)}">Copy welcome message</button>
      <span class="muted small">&nbsp;Paste it into WhatsApp or email to the owner.</span></div>`;
    $('#handover').hidden = false;
    $('#handover').scrollIntoView({ behavior: 'smooth', block: 'start' });
  }

  document.addEventListener('click', async (ev) => {
    const b = ev.target.closest('button');
    if (!b) return;
    if (b.dataset.copy !== undefined) {
      await navigator.clipboard.writeText(b.dataset.copy).catch(() => {});
      const t = b.textContent;
      b.textContent = 'Copied';
      setTimeout(() => { b.textContent = t; }, 1200);
      return;
    }
    const c = clients[+b.dataset.i];
    if (b.dataset.act === 'link') handover(c, c.enroll_key);
    if (b.dataset.act === 'rotate') {
      if (!confirm(`Give ${c.name} a new counter key?\n\nThe old link stops working for new counters. Counters already connected keep working until their sign-in expires; then they need the new link (unsent bills are kept).`)) return;
      const r = await api(`/clients/${c.id}/enroll-key`, { method: 'POST' }).catch((e) => alert(e.message));
      if (r) { await load(); handover(c, r.enroll_key); }
    }
  });

  $('#key-form').addEventListener('submit', (ev) => {
    ev.preventDefault();
    sessionStorage.setItem(KEY, $('#key').value.trim());
    load();
  });
  $('#lock-btn').addEventListener('click', () => { sessionStorage.removeItem(KEY); $('#handover').hidden = true; showLock(); });

  $('#new-form').addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    f.querySelectorAll('.bad').forEach((x) => x.classList.remove('bad'));
    $('#new-error').textContent = '';
    const body = Object.fromEntries(new FormData(f).entries());
    body.gst_rate_bp = +body.gst_rate_bp;
    const btn = f.querySelector('button[type=submit]');
    btn.disabled = true;
    try {
      const c = await api('/clients', { method: 'POST', body: JSON.stringify(body) });
      f.reset();
      await load();
      handover(c, c.enroll_key, c.owner.name);
    } catch (e) {
      $('#new-error').textContent = e.message;
      if (e.field && f.elements[e.field]) { f.elements[e.field].classList.add('bad'); f.elements[e.field].focus(); }
      if (e.status === 401) showLock(e.message);
    } finally {
      btn.disabled = false;
    }
  });

  if (sessionStorage.getItem(KEY)) load(); else showLock();
})();
