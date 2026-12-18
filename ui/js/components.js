// Shared building blocks: severity chips, issue lists, the generic result sections (key/value lists and sortable
// tables), live meters and sparklines, overview cards. NBADash's card, table and section styles (app.css unchanged);
// the sports pieces (logos, game cards, team banner, week bar) are gone.
import { h, ago, fmtBytes } from './util.js';
import * as S from './store.js';
import { calc } from './formulas.js';
import * as bridge from './bridge.js';
import { ownerActions } from './appowner.js';
import * as AN from './analyst.js';
import { cveVerify } from './cve.js';

// ---- small pieces ------------------------------------------------------------------------------------------------
export const emptyState = (title, body, action) =>
  h('div', { class: 'empty' }, h('h3', null, title), body ? h('p', null, body) : null, action || null);

export function sectionHead(title, sub, right) {
  return h('div', { class: 'section-head' },
    h('h2', null, title, sub ? h('small', null, sub) : null),
    right || null);
}

// A failed check, as a note with the Refresh hint (the page never retries on its own).
export function failNote(err) {
  return h('div', { class: 'card pad warn' }, h('b', null, 'This check failed. '), String(err), h('br'), h('small', null, 'Press Refresh (F5) to run it again.'));
}

const SEV_LABEL = { critical: 'Critical', warning: 'Warning', info: 'Info' };
// calc() sets class 'calc'; put our classes after it so both apply
const withCalc = (key, cls) => ({ ...calc(key), class: `${cls} calc` });
export const sevChip = (sev, text) => h('span', withCalc(sev, `chip sev sev-${sev}`), text ?? SEV_LABEL[sev] ?? sev);

// Counts as chips: 2 critical, 1 warning, 3 info (zeros left out). Empty when there is nothing.
export { withCalc };
export function sevCounts(n, { showZero = false } = {}) {
  const parts = ['critical', 'warning', 'info'].filter((s) => showZero || n[s]).map((s) => sevChip(s, `${n[s]} ${s === 'warning' && n[s] !== 1 ? 'warnings' : s}`));
  return parts.length ? h('span', { class: 'sev-counts' }, parts) : null;
}
export const worstSev = (n) => (n.critical ? 'critical' : n.warning ? 'warning' : n.info ? 'info' : '');

export function issueList(issues, { link = false } = {}) {
  if (!issues.length) return null;
  return h('ul', { class: 'issues' }, issues.map((i) => {
    const pg = S.pageOfCheck(i.check);
    return h('li', { class: `issue sev-${i.sev}` },
      sevChip(i.sev),
      h('span', { class: 'issue-text' },
        h('span', i.c ? { ...calc(i.c) } : null, i.text),
        i.hint ? h('small', null, i.hint) : null,
        // a vulnerability's page (CISA or NVD only; the backend checks the address and opens the default browser)
        i.link ? h('a', { class: 'issue-ext', href: i.link, onclick: (e) => { e.preventDefault(); e.stopPropagation(); bridge.request('open.url', { url: i.link }).catch(() => {}); } }, `${i.linkText || 'Details'} \u2197`) : null,
        // a service or device problem: the app it belongs to, with Repair / Uninstall (confirmed each time)
        i.ref ? ownerActions(i.ref) : null,
        // a CISA name match: check the installed version against NVD's affected ranges
        i.cve ? cveVerify(i) : null,
        // the Analyst (opt-in AI): look into this one issue
        AN.ready() ? h('button', { class: 'issue-ai', type: 'button', title: 'Ask Analyst to work out the cause and how to fix it', onclick: (e) => { e.stopPropagation(); AN.diagnose(i).catch((err) => alert(err.message)); } }, 'Diagnose') : null),
      link && i.check === 'sensors' ? h('a', { class: 'issue-go', href: '#/sensors' }, 'Sensors \u203a') : link && pg ? h('a', { class: 'issue-go', href: `#/p/${pg.id}` }, `${pg.short || pg.title} \u203a`) : null);
  }));
}

export function unavailableList(list) {
  if (!list.length) return null;
  return h('div', { class: 'unavail' },
    list.map((u) => {
      const admin = u.why === 'Needs admin';
      return h('span', { class: 'unavail-item' },
        h('span', admin ? withCalc('needsadmin', 'chip chip-admin') : { class: 'chip' }, admin ? 'Needs admin' : 'Not available'),
        ' ', u.what, admin ? null : h('small', null, ` \u2014 ${String(u.why || '').replace(/^Not available:?\s*/, '') || 'not reported'}`));
    }));
}

// ---- result sections -------------------------------------------------------------------------------------------
function kvSection(s) {
  return h('section', { class: 'card pad rsec' },
    s.title ? h('h3', { class: 'sub' }, s.title) : null,
    h('dl', { class: 'kv' }, s.rows.map((r) => [
      h('dt', null, r.c ? h('span', calc(r.c), r.l) : r.l),
      h('dd', { class: r.p ? 'pii' : null, title: r.p ? 'Identifying: hidden in exports unless you include identifiers' : null }, r.v === '' || r.v == null ? h('span', { class: 'muted' }, '—') : r.v)])));
}

// Sortable table, with a filter box for long lists (NBADash's .tbl). Sort and filter stay while the page is open.
const tableState = new Map();      // `${check}:${title}` -> { key, dir, q }
function tableSection(s, check) {
  const id = `${check}:${s.title}`;
  const st = tableState.get(id) || { key: '', dir: 1, q: '' };
  tableState.set(id, st);
  const box = h('section', { class: 'card pad rsec' });
  const body = h('div', { class: 'scroll-x tbl-wrap' });
  const count = h('small', { class: 'tbl-count' });
  const draw = () => {
    const q = st.q.trim().toLowerCase();
    let rows = s.rows;
    if (q) rows = rows.filter((r) => s.cols.some((c) => String(r[c.k] ?? '').toLowerCase().includes(q)));
    if (st.key) {
      const col = s.cols.find((c) => c.k === st.key);
      rows = [...rows].sort((a, b) => {
        const x = a[st.key], y = b[st.key];
        if (col?.n) return ((Number(x) || 0) - (Number(y) || 0)) * st.dir;
        return String(x ?? '').localeCompare(String(y ?? ''), undefined, { numeric: true }) * st.dir;
      });
    }
    count.textContent = q ? `${rows.length} of ${s.rows.length}` : `${s.rows.length}`;
    body.replaceChildren(h('table', { class: 'tbl rtbl' },
      h('thead', null, h('tr', null, s.cols.map((c) => h('th', {
        class: `${c.n ? 'num' : 'txt'} ${st.key === c.k ? 'sorted' : ''}`, scope: 'col', 'aria-sort': st.key === c.k ? (st.dir > 0 ? 'ascending' : 'descending') : null,
      }, h('button', { type: 'button', class: 'th-btn', title: 'Sort', onclick: () => { st.dir = st.key === c.k ? -st.dir : 1; st.key = c.k; draw(); } },
        c.c ? h('span', calc(c.c), c.t) : c.t, st.key === c.k ? (st.dir > 0 ? ' ▴' : ' ▾') : null))))),
      h('tbody', null, rows.length ? rows.map((r) => h('tr', null, s.cols.map((c) => {
        const text = r[c.k] == null || r[c.k] === '' ? '\u2014' : String(r[c.k]);
        const cmd = c.copy ? r[c.copy] : '';
        return h('td', { class: `${c.n ? 'num' : 'txt'} ${c.p ? 'pii' : ''}` }, cmd ? copyCell(text, cmd) : text);
      }))) :
        h('tr', null, h('td', { colspan: s.cols.length, class: 'txt muted' }, q ? 'Nothing matches.' : 'Nothing to show.')))));
  };
  const filter = s.filter ? h('input', { type: 'search', class: 'tbl-filter', placeholder: 'Filter...', value: st.q, 'aria-label': `Filter ${s.title}`, oninput: (e) => { st.q = e.target.value; draw(); } }) : null;
  box.append(h('div', { class: 'rsec-head' }, h('h3', { class: 'sub' }, s.title, ' ', count), filter), body);
  if (s.note) box.append(h('p', { class: 'rsec-note' }, h('small', null, s.note)));
  draw();
  return box;
}

// A cell that copies a command: hover shows it, click copies it to the clipboard. SystemDash never runs it.
function copyCell(text, cmd) {
  const b = h('button', { class: 'copy-cell', type: 'button', title: `Click to copy:\n${cmd}`, 'aria-label': `Copy: ${cmd}` },
    h('span', null, text), h('span', { class: 'copy-ico', 'aria-hidden': 'true' }, '\u2398'), h('span', { class: 'copy-tip' }, cmd));
  b.addEventListener('click', async (e) => {
    e.stopPropagation();
    let ok = false;
    try { await navigator.clipboard.writeText(cmd); ok = true; } catch {
      try { const t = h('textarea', { style: { position: 'fixed', opacity: '0' } }, cmd); document.body.append(t); t.select(); ok = document.execCommand('copy'); t.remove(); } catch { ok = false; }
    }
    b.classList.add(ok ? 'copied' : 'copy-failed');
    b.querySelector('.copy-tip').textContent = ok ? 'Copied: paste it in Command Prompt or PowerShell' : 'Could not copy. Select the command in the hover text instead.';
    setTimeout(() => { b.classList.remove('copied', 'copy-failed'); b.querySelector('.copy-tip').textContent = cmd; }, 2200);
  });
  return b;
}

export function renderSections(r) {
  return (r.sections || []).filter((s) => s.kind === 'table' || (s.rows || []).length).map((s) => (s.kind === 'table' ? tableSection(s, r.id) : kvSection(s)));
}

// ---- live ------------------------------------------------------------------------------------------------------
export const fmtRate = (bps) => `${fmtBytes(bps || 0)}/s`;

export function sparkline(values, { max = 100, w = 120, hgt = 30, cls = '' } = {}) {
  const v = values.filter((x) => Number.isFinite(x));
  const svgNS = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(svgNS, 'svg');
  svg.setAttribute('viewBox', `0 0 ${w} ${hgt}`); svg.setAttribute('width', w); svg.setAttribute('height', hgt);
  svg.setAttribute('class', `spark ${cls}`); svg.setAttribute('aria-hidden', 'true');
  if (v.length < 2) return svg;
  const top = Math.max(max, ...v) || 1;
  const step = w / (v.length - 1);
  const pts = v.map((x, i) => `${(i * step).toFixed(1)},${(hgt - 1 - (x / top) * (hgt - 2)).toFixed(1)}`);
  const area = document.createElementNS(svgNS, 'path');
  area.setAttribute('d', `M0,${hgt} L${pts.join(' L')} L${w},${hgt} Z`); area.setAttribute('class', 'spark-area');
  const line = document.createElementNS(svgNS, 'polyline');
  line.setAttribute('points', pts.join(' ')); line.setAttribute('class', 'spark-line');
  svg.append(area, line);
  return svg;
}

export function meter(pct, sev = '') {
  const p = Math.max(0, Math.min(100, Number(pct) || 0));
  return h('span', { class: `meter ${sev}` }, h('i', { style: { width: `${p}%` } }));
}

// The live readings a page shows: [{ label, value, calc, spark: [..], max }]
export function liveItems(pageId) {
  const n = S.state.liveNow; const hist = S.state.liveHist;
  if (!n) return [];
  const col = (k) => hist.map((x) => x[k]);
  const base = S.result('cpu')?.extra?.baseMHz;
  switch (pageId) {
    case 'cpu': return [
      { label: 'CPU', value: `${n.cpu ?? 0}%`, calc: 'cpu', spark: col('cpu'), pct: n.cpu },
      n.perfPct != null && base ? { label: 'Effective clock', value: `${((base * n.perfPct) / 100000).toFixed(2)} GHz`, calc: 'perf', spark: col('perfPct'), max: 150 } : null,
    ].filter(Boolean);
    case 'memory': return n.memTotal ? [{ label: 'Memory in use', value: `${fmtBytes(n.memUsed)} of ${fmtBytes(n.memTotal)} (${Math.round((100 * n.memUsed) / n.memTotal)}%)`, calc: 'memuse', spark: hist.map((x) => (x.memTotal ? (100 * x.memUsed) / x.memTotal : null)), pct: (100 * n.memUsed) / n.memTotal }] : [];
    case 'storage': return [
      { label: 'Disk read', value: fmtRate(n.diskR), spark: col('diskR'), max: 1 },
      { label: 'Disk write', value: fmtRate(n.diskW), spark: col('diskW'), max: 1 },
      { label: 'Disk busy', value: `${n.diskBusy ?? 0}%`, calc: 'diskbusy', spark: col('diskBusy'), pct: n.diskBusy },
    ];
    case 'network': return [
      { label: 'Download', value: fmtRate(n.netRx), calc: 'netrate', spark: col('netRx'), max: 1 },
      { label: 'Upload', value: fmtRate(n.netTx), calc: 'netrate', spark: col('netTx'), max: 1 },
    ];
    case 'gpu': return n.gpu != null || hist.some((x) => x.gpu != null) ? [{ label: 'GPU 3D', value: `${n.gpu ?? hist.filter((x) => x.gpu != null).pop()?.gpu ?? 0}%`, calc: 'gpu3d', spark: col('gpu'), pct: n.gpu }] : [];
    default: return [];
  }
}

export function livePanel(pageId) {
  const items = liveItems(pageId);
  const box = h('div', { class: 'live-panel' });
  if (S.state.halted) { box.append(h('small', { class: 'muted' }, 'Live counters are paused.')); return box; }
  if (!S.state.settings.liveOn) { box.append(h('small', { class: 'muted' }, 'Live counters are off (Settings > Live counters).')); return box; }
  if (!items.length) { box.append(h('small', { class: 'muted' }, 'Waiting for the first reading...')); return box; }
  items.forEach((it) => box.append(h('div', { class: 'live-item' },
    h('span', { class: 'live-label' }, it.calc ? h('span', calc(it.calc), it.label) : it.label),
    h('b', { class: 'live-value' }, it.value),
    sparkline(it.spark, { max: it.max ?? 100, w: 160, hgt: 34 }))));
  if (pageId === 'cpu' && S.state.liveNow?.cores?.length) {
    box.append(h('div', { class: 'cores', title: 'Use per logical processor' }, S.state.liveNow.cores.map((c, i) => h('span', { class: 'core', title: `CPU ${i}: ${c}%` }, h('i', { style: { height: `${Math.max(2, c)}%` } })))));
  }
  return box;
}

// Compact live line for an overview card.
export function liveLine(pageId) {
  const items = liveItems(pageId);
  if (!items.length || S.state.halted || !S.state.settings.liveOn) return null;
  const it = items[0];
  return h('div', { class: 'card-live' }, h('span', { class: 'live-dot', 'aria-hidden': 'true' }), h('span', null, `${it.label} `, h('b', null, it.value)), sparkline(it.spark, { max: it.max ?? 100, w: 90, hgt: 22 }));
}

// ---- overview card ------------------------------------------------------------------------------------------------
export function pageCard(p) {
  const res = p.checks.map((id) => S.result(id)).filter(Boolean);
  const n = S.issueCounts(p.checks);
  const worst = worstSev(n);
  const facts = res.flatMap((r) => r.facts || []).slice(0, 4);
  const at = S.checkedAt(p.checks);
  const loadingNow = p.checks.some((id) => S.keyLoading(`check:${id}`)) && S.state.sync.running;
  const failed = p.checks.map((id) => S.keyError(`check:${id}`)).find(Boolean);
  const go = () => { location.hash = `#/p/${p.id}`; };
  return h('article', {
    class: `card pcard ${worst ? 'has-' + worst : ''}`, 'data-page': p.id, tabindex: '0', role: 'link', 'aria-label': p.title,
    onclick: go, onkeydown: (e) => { if (e.key === 'Enter') go(); },
  },
    h('header', { class: 'pcard-head' }, h('h3', null, p.title), sevCounts(n)),
    facts.length ? h('dl', { class: 'kv pcard-facts' }, facts.map((f) => [h('dt', null, f.c ? h('span', calc(f.c), f.l) : f.l), h('dd', { class: f.p ? 'pii' : null }, f.v === '' ? '—' : f.v)]))
      : h('p', { class: 'muted pcard-empty' }, failed ? 'The check failed.' : loadingNow ? 'Checking...' : 'Not checked yet.',
        p.online && !loadingNow ? h('button', { class: 'btn pcard-btn', type: 'button', disabled: S.state.halted || S.state.sync.running ? true : null, onclick: (e) => { e.stopPropagation(); S.runChecks(p.checks).catch(() => {}); } }, 'Check now') : null),
    p.live ? liveLine(p.id) : null,
    h('footer', { class: 'pcard-foot' }, h('small', null, loadingNow ? 'Checking now...' : at ? `Checked ${ago(at)}${p.online ? ' \u00b7 online' : ''}` : p.online ? 'Goes online when checked' : ''), h('span', { class: 'go' }, 'Details ›')));
}
