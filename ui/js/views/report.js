// Export: a report of the saved results as HTML or JSON. Identifiers are hidden by default; the person can tick
// "include identifiers". The page builds the file (it already has the results); the backend only writes it into
// %LOCALAPPDATA%\SystemDash\reports, with a name it chooses, and can show it in Explorer. Product keys and
// credentials are never collected, so they can never be in a report.
import * as S from '../store.js';
import * as bridge from '../bridge.js';
import { h } from '../util.js';
import { overlay } from './settings.js';

const HIDDEN = '[hidden]';
const FREE_TEXT = new Set(['message', 'detail', 'command', 'text', 'hint']);
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const reEsc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

// Names to scrub from every text: computer, user (with and without domain), domain.
function identifiers() {
  const out = new Set();
  const sys = S.result('system');
  (sys?.sections || []).forEach((sec) => (sec.rows || []).forEach((r) => {
    if (!r.p || !r.v) return;
    if (/computer name/i.test(r.l)) out.add(r.v);
    if (/user/i.test(r.l)) { out.add(r.v); const u = r.v.split('\\').pop(); if (u) out.add(u); const d = r.v.split('\\')[0]; if (d && d !== r.v) out.add(d); }
    if (/domain|workgroup/i.test(r.l) && !/^workgroup$/i.test(r.v)) out.add(r.v);
  }));
  return [...out].filter((x) => x && x.length >= 3).sort((a, b) => b.length - a.length);
}

export function redact(results, include) {
  const copy = JSON.parse(JSON.stringify(results));
  if (include) return copy;
  const names = identifiers();
  const nameRe = names.length ? new RegExp(names.map(reEsc).join('|'), 'gi') : null;
  const scrub = (v, freeText) => {
    if (typeof v !== 'string') return v;
    let t = v.replace(/([A-Za-z]:\\Users\\)([^\\"';]+)/g, '$1[user]');
    if (nameRe) t = t.replace(nameRe, '[name]');
    t = t.replace(/\b([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b/g, '[mac]');
    if (freeText) t = t.replace(/\b(?:\d{1,3}\.){3}\d{1,3}\b/g, '[ip]').replace(/\b(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{1,4}\b/gi, '[ip]');
    return t;
  };
  for (const r of copy) {
    r.facts = (r.facts || []).map((f) => ({ ...f, v: f.p ? HIDDEN : scrub(f.v, false) }));
    r.issues = (r.issues || []).map((i) => ({ ...i, text: scrub(i.text, true), hint: scrub(i.hint, true) }));
    for (const s of r.sections || []) {
      if (s.kind === 'kv') s.rows = (s.rows || []).map((x) => ({ ...x, v: x.p ? HIDDEN : scrub(x.v, false) }));
      else {
        const pii = new Set((s.cols || []).filter((c) => c.p).map((c) => c.k));
        s.rows = (s.rows || []).map((row) => Object.fromEntries(Object.entries(row).map(([k, v]) => [k, pii.has(k) ? HIDDEN : scrub(v, FREE_TEXT.has(k))])));
      }
    }
  }
  return copy;
}

function buildJson(results, include) {
  return JSON.stringify({
    app: 'SystemDash', version: S.state.version, created: new Date().toISOString(),
    identifiers: include ? 'included' : 'hidden', issues: S.issueCounts(), checks: results,
  }, null, 2);
}

function buildHtml(results, include) {
  const n = S.issueCounts();
  const sev = (s) => `<span class="sev ${esc(s)}">${esc(s)}</span>`;
  const parts = [];
  parts.push(`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>SystemDash report</title><style>
body{font:14px/1.45 "Segoe UI",system-ui,sans-serif;margin:0;background:#f4f5f8;color:#131722}main{max-width:1100px;margin:0 auto;padding:24px}
h1{font-size:22px;margin:0 0 4px}h2{font-size:17px;margin:28px 0 8px}h3{font-size:14px;margin:14px 0 6px;color:#444}
.card{background:#fff;border:1px solid #dfe3ea;border-radius:12px;padding:14px 16px;margin:10px 0}.muted{color:#667085}
table{border-collapse:collapse;width:100%;font-size:13px}th,td{text-align:left;padding:5px 8px;border-bottom:1px solid #eef0f5;vertical-align:top}th{color:#667085;font-size:11px;text-transform:uppercase}
dl{display:grid;grid-template-columns:max-content 1fr;gap:4px 16px;margin:0}dt{color:#667085}dd{margin:0}
.sev{display:inline-block;padding:1px 8px;border-radius:999px;font-size:11px;font-weight:600;text-transform:capitalize}.critical{background:#fde2e4;color:#b42318}.warning{background:#fef0c7;color:#b54708}.info{background:#eef0f5;color:#475467}
ul{padding-left:18px}li{margin:3px 0}small{color:#667085}</style></head><body><main>`);
  parts.push(`<h1>SystemDash report</h1><p class="muted">${esc(new Date().toLocaleString())} &middot; SystemDash v${esc(S.state.version)} &middot; identifiers ${include ? '<b>included</b>' : 'hidden'}</p>`);
  parts.push(`<div class="card"><b>${n.critical} critical, ${n.warning} warnings, ${n.info} info</b><ul>`);
  results.flatMap((r) => (r.issues || []).map((i) => ({ ...i, title: r.title }))).sort((a, b) => S.sevRank(a.sev) - S.sevRank(b.sev))
    .forEach((i) => parts.push(`<li>${sev(i.sev)} ${esc(i.text)} <small>(${esc(i.title)})</small>${i.hint ? `<br><small>${esc(i.hint)}</small>` : ''}</li>`));
  parts.push('</ul></div>');
  for (const r of results) {
    parts.push(`<h2>${esc(r.title)} <small>checked ${esc(new Date(r.at).toLocaleString())}</small></h2>`);
    if ((r.unavailable || []).length) parts.push(`<p class="muted">Skipped: ${r.unavailable.map((u) => `${esc(u.what)} (${esc(u.why)})`).join('; ')}</p>`);
    for (const s of r.sections || []) {
      parts.push(`<div class="card"><h3>${esc(s.title)}</h3>`);
      if (s.kind === 'kv') parts.push(`<dl>${(s.rows || []).map((x) => `<dt>${esc(x.l)}</dt><dd>${esc(x.v) || '&mdash;'}</dd>`).join('')}</dl>`);
      else parts.push(`<table><thead><tr>${(s.cols || []).map((c) => `<th>${esc(c.t)}</th>`).join('')}</tr></thead><tbody>${(s.rows || []).map((row) => `<tr>${(s.cols || []).map((c) => `<td>${esc(row[c.k])}</td>`).join('')}</tr>`).join('')}</tbody></table>`);
      if (s.note) parts.push(`<p><small>${esc(s.note)}</small></p>`);
      parts.push('</div>');
    }
  }
  parts.push('<p class="muted"><small>Made by SystemDash. Read-only: nothing on the PC was changed. Product keys and passwords are never collected.</small></p></main></body></html>');
  return parts.join('\n');
}

export function openReport() {
  overlay((close) => {
    let include = false;
    let fmt = 'html';
    const body = h('div');
    const paint = (saved, err) => {
      const ids = S.state.checksList.map((c) => c.id).filter((id) => S.result(id));
      body.replaceChildren(...[
        h('p', null, `${ids.length} of ${S.state.checksList.length} checks have results to export.`),
        h('p', null, h('b', null, 'Format '), h('span', { class: 'seg' }, [['html', 'HTML (to read)'], ['json', 'JSON (data)']].map(([k, label]) => h('button', { type: 'button', class: fmt === k ? 'active' : '', onclick: () => { fmt = k; paint(); } }, label)))),
        h('p', null, h('label', null, h('input', { type: 'checkbox', checked: include ? true : null, onchange: (e) => { include = e.target.checked; paint(); } }),
          ' Include identifiers ', h('small', null, '(computer and user name, serial numbers, network and MAC addresses, Wi-Fi name)'))),
        include ? h('div', { class: 'card pad warn' }, h('b', null, 'This report will identify your PC. '), 'Only share it with someone you trust, and read it first.') : h('p', null, h('small', null, 'Identifiers are replaced with [hidden], [name], [user], [ip] or [mac]. Product keys and passwords are never collected.')),
        saved ? h('div', { class: 'card pad' }, h('b', null, 'Saved: '), saved.name, h('br'), h('small', null, saved.folder),
          h('p', null, h('button', { class: 'btn', type: 'button', onclick: () => bridge.request('report.folder', { name: saved.name }).catch(() => {}) }, 'Show in folder')),
          h('small', null, 'Read it before you share it anywhere.')) : null,
        err ? h('p', { class: 'warn-text' }, err) : null,
        h('p', { style: { textAlign: 'right', display: 'flex', gap: '8px', justifyContent: 'flex-end' } },
          h('button', { class: 'btn', type: 'button', onclick: close }, 'Close'),
          h('button', { class: 'btn primary', type: 'button', disabled: ids.length ? null : true, onclick: async () => {
            try {
              const results = redact(ids.map((id) => S.result(id)), include);
              const content = fmt === 'json' ? buildJson(results, include) : buildHtml(results, include);
              const r = await bridge.request('report.save', { format: fmt, content });
              paint(r);
            } catch (e) { paint(null, e.message); }
          } }, 'Save report'))].filter(Boolean));
    };
    paint();
    return h('div', null, h('h2', null, 'Export report'), body);
  });
}
