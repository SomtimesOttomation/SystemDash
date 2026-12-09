// Sensors: a gamer-style sensor panel fed by HWiNFO (shared memory, else the HWiNFO Gadget values). Neon dials with
// clock and power rings, a per-core map, a rolling graph, bars for fans and board, a power total and limit chips.
// Every sensor gets a widget (Edit panel): Dial, Dial ring, Graph, Bar, Number, Core map, Alert only or Hidden, with
// warning and critical limits. Limits feed the health seat map, the issue list and the launcher badge.
// Read-only: SystemDash reads what HWiNFO already measures and never changes fans, clocks or voltages.
import * as S from '../store.js';
import * as bridge from '../bridge.js';
import { h } from '../util.js';
import { overlay } from './settings.js';

export const KINDS = [['dial', 'Dial'], ['ring', 'Dial ring'], ['graph', 'Graph'], ['bar', 'Bar'], ['number', 'Number'], ['coremap', 'Core map'], ['alert', 'Alert only'], ['hidden', 'Hidden']];
const COL = { ok: 'var(--s-ok)', warn: 'var(--s-warn)', bad: 'var(--s-bad)' };
const lvl = (v, e) => (e && e.crit != null && v >= e.crit ? 'bad' : e && e.warn != null && v >= e.warn ? 'warn' : 'ok');
const esc = (t) => String(t ?? '');

// ---- the layout: saved per sensor, else a sensible default from HWiNFO's names ----------------------------------
const isCpuDev = (d) => /^CPU \[/i.test(d);
const isGpuDev = (d) => /^GPU \[/i.test(d);
export function autoEntry(n) {
  const l = n.label, d = n.dev;
  if (isCpuDev(d)) {
    if (/^(CPU \(Tctl\/Tdie\)|CPU Package|CPU \(Tctl\)|Core Max)$/i.test(l)) return { w: 'dial', warn: 80, crit: 90 };
    if (/^(CPU Package Power|CPU PPT)$/i.test(l)) return { w: 'ring' };
    if (/^Core Clocks \(avg\)$|^Average Effective Clock$/i.test(l)) return { w: 'ring' };
    if (/^(Core|P-core|E-core) \d+( T\d)? Clock|^Core \d+ Clock \(perf/i.test(l)) return { w: 'coremap' };
    if (/^(CPU Core Voltage|Vcore|Core VID)/i.test(l)) return { w: 'number', warn: 1.35, crit: 1.4 };
    if (/^Total CPU Usage$/i.test(l)) return { w: 'number' };
    if (/^Thermal Throttling|^Thermal Limit/i.test(l)) return { w: 'alert', warn: 1 };
    return { w: 'hidden' };
  }
  if (isGpuDev(d)) {
    if (/^GPU Temperature$/i.test(l)) return { w: 'dial', warn: 80, crit: 86 };
    if (/^GPU (Clock|Power)$/i.test(l)) return { w: 'ring' };
    if (/Hot ?Spot/i.test(l)) return { w: 'number', warn: 95, crit: 102 };
    if (/Memory Junction/i.test(l)) return { w: 'number', warn: 95, crit: 100 };
    if (/^GPU Core Load$|^GPU D3D Usage$/i.test(l)) return { w: 'number' };
    if (/^GPU Fan/i.test(l)) return { w: 'bar' };
    return { w: 'hidden' };
  }
  if (n.kind === 'fan') return { w: 'bar' };
  if (/RTSS|Framerate/i.test(d + l) && /^Framerate$|^Frame ?rate/i.test(l)) return { w: 'number' };
  if (n.kind === 'temp' && /MOS|VRM/i.test(l)) return { w: 'bar', warn: 90, crit: 100 };
  if (n.kind === 'temp' && /DIMM/i.test(l)) return { w: 'bar', warn: 60, crit: 70 };
  if (n.kind === 'temp' && /^Drive Temperature$|Composite/i.test(l)) return { w: 'bar', warn: 65, crit: 72 };
  return { w: 'hidden' };
}
export function layout() {
  const saved = S.state.settings.sensorLayout || {};
  const out = new Map();
  (S.state.sensors.names || []).forEach((n, i) => out.set(n.k, { ...n, i, ...(saved[n.k] || autoEntry(n)) }));
  return out;
}
const val = (e) => S.state.sensors.v?.[e.i];
const hist = (e) => S.state.sensors.hist.get(e.k) || [];
const fmt = (e, v) => (v == null || Number.isNaN(v) ? '—' : e.unit === 'V' ? v.toFixed(3) : Math.abs(v) >= 100 ? Math.round(v).toLocaleString() : (Math.round(v * 10) / 10).toString());
function range(e) {
  const seen = Math.max(...hist(e), val(e) || 0);
  switch (e.kind) {
    case 'temp': return [20, Math.max(100, (e.crit || 0) + 5)];
    case 'usage': return [0, 100];
    case 'volt': return [0, Math.max(1.5, seen * 1.1)];
    case 'fan': return [0, Math.max(2400, seen * 1.1)];
    default: return [0, Math.max(1, seen * 1.15)];
  }
}
const frac = (e, v) => { const [lo, hi] = range(e); return Math.max(0, Math.min(1, ((v ?? lo) - lo) / (hi - lo || 1))); };

// ---- alerts: computed on every reading, reported to the backend for the launcher badge ---------------------------
let lastAlerts = '';
export function sensorAlerts() {
  const out = [];
  layout().forEach((e) => {
    if (e.w === 'hidden' || (e.warn == null && e.crit == null)) return;
    const v = val(e); if (v == null) return;
    const l = lvl(v, e);
    out.push({ e, v, l });
  });
  return out;
}
export function reportAlerts() {
  const a = sensorAlerts();
  const n = { critical: a.filter((x) => x.l === 'bad').length, warning: a.filter((x) => x.l === 'warn').length };
  const key = `${n.critical}/${n.warning}`;
  S.state.sensorIssues = a.filter((x) => x.l !== 'ok').map((x) => ({ sev: x.l === 'bad' ? 'critical' : 'warning', check: 'sensors', text: `${x.e.label} is ${fmt(x.e, x.v)} ${x.e.unit} (${x.l === 'bad' ? 'critical' : 'warning'} limit ${x.l === 'bad' ? x.e.crit : x.e.warn} ${x.e.unit}).`, hint: `${x.e.dev}. Limits are set in Sensors > Edit panel.` }));
  S.state.sensorSeats = a.map((x) => ({ color: x.l === 'bad' ? 'red' : x.l === 'warn' ? 'yellow' : 'green', label: `${x.e.label}: ${fmt(x.e, x.v)} ${x.e.unit}`, page: 'sensors' }));
  if (key !== lastAlerts) { lastAlerts = key; bridge.request('sensors.alerts', n).catch(() => {}); }
}

// ---- drawing ----------------------------------------------------------------------------------------------------
const NS = 'http://www.w3.org/2000/svg';
function ringPath(cx, cy, r, f) {
  const a0 = -210, sweep = 240 * Math.max(0, Math.min(1, f));
  const p = (deg) => { const t = (deg * Math.PI) / 180; return [(cx + r * Math.cos(t)).toFixed(1), (cy + r * Math.sin(t)).toFixed(1)]; };
  const [x1, y1] = p(a0), [x2, y2] = p(a0 + sweep);
  return `M${x1} ${y1} A${r} ${r} 0 ${sweep > 180 ? 1 : 0} 1 ${x2} ${y2}`;
}
function svg(html, w, hgt, cls) { const s = document.createElementNS(NS, 'svg'); s.setAttribute('viewBox', `0 0 ${w} ${hgt}`); s.setAttribute('class', cls || ''); s.innerHTML = html; return s; }
const escAttr = (t) => String(t).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

function dialCard(main, rings, numbers, accent) {
  const v = val(main), l = lvl(v, main), color = l === 'ok' ? accent : COL[l];
  const ringCols = ['#9b8cff', '#ffb020'];
  let g = `<defs><filter id="sglow" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="3" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge></filter></defs>`;
  g += `<path d="${ringPath(130, 130, 112, 1)}" stroke="var(--s-track)" stroke-width="16" fill="none" stroke-linecap="round"/>`;
  if (frac(main, v) > 0.002) g += `<path d="${ringPath(130, 130, 112, frac(main, v))}" stroke="${color}" stroke-width="16" fill="none" stroke-linecap="round" filter="url(#sglow)"/>`;
  rings.slice(0, 2).forEach((e, i) => {
    const r = 88 - i * 16;
    g += `<path d="${ringPath(130, 130, r, 1)}" stroke="var(--s-track)" stroke-width="8" fill="none" stroke-linecap="round"/>`;
    const f = frac(e, val(e)); if (f > 0.002) g += `<path d="${ringPath(130, 130, r, f)}" stroke="${ringCols[i]}" stroke-width="8" fill="none" stroke-linecap="round"/>`;
  });
  const big = main.kind === 'temp' || main.kind === 'usage' ? (v == null ? '\u2014' : String(Math.round(v))) : fmt(main, v);
  g += `<text x="130" y="126" text-anchor="middle" class="s-num" font-size="${big.length > 3 ? 46 : 60}" font-weight="700" fill="${color}">${escAttr(big)}<tspan font-size="22" fill="var(--s-muted)">${escAttr(main.unit)}</tspan></text>`;
  g += `<text x="130" y="154" text-anchor="middle" font-size="11" fill="var(--s-muted)" letter-spacing="1">${escAttr(main.label.toUpperCase().slice(0, 22))}</text>`;
  g += `<text x="130" y="238" text-anchor="middle" class="s-num" font-size="18">${rings.slice(0, 2).map((e, i) => `<tspan fill="${ringCols[i]}">${escAttr(fmt(e, val(e)))} ${escAttr(e.unit)}</tspan>`).join('<tspan fill="var(--s-muted)">  ·  </tspan>')}</text>`;
  return h('div', { class: 's-card s-dial' },
    svg(g, 260, 260, 's-dialsvg'),
    h('div', { class: 's-side' },
      h('div', { class: 's-dev' }, main.dev),
      numbers.slice(0, 6).map((e) => { const nv = val(e), nl = lvl(nv, e); return h('div', { class: 's-mini' }, h('small', null, e.label), h('b', { class: 's-num', style: { color: nl === 'ok' ? null : COL[nl] } }, fmt(e, nv)), h('i', null, e.unit)); })));
}

function heat(t) { const s = [[0, '#123b63'], [55, '#0f7fb0'], [66, '#1fbf8f'], [78, '#c98a12'], [88, '#d63a3a']]; let c = s[0][1]; for (const [k, v] of s) if (t >= k) c = v; return c; }
function coreMap(list, all) {
  // pair each core clock with that core's temperature and load when HWiNFO has them
  const find = (re) => [...all.values()].find((e) => re.test(e.label) && e.dev === list[0].dev);
  const vals = list.map((e) => val(e) || 0);
  const best = vals.indexOf(Math.max(...vals));
  const avg = vals.reduce((a, b) => a + b, 0) / (vals.length || 1);
  return h('div', { class: 's-card s-box' },
    h('h2', null, h('span', null, 'CORE MAP'), h('span', { class: 's-num' }, `AVG ${(avg / 1000).toFixed(2)} · MAX ${(Math.max(...vals) / 1000).toFixed(2)} GHz`)),
    h('div', { class: 's-cores' }, list.map((e, i) => {
      const m = e.label.match(/(Core|P-core|E-core) (\d+)( T(\d))?/i);
      const num = m ? m[2] : String(i);
      const t = [...all.values()].find((x) => x.kind === 'temp' && x.dev === e.dev && new RegExp(`^(Core|P-core|E-core) ?${num}( \\(.*\\))?( Temperature)?$`, 'i').test(x.label));
      const u = find(new RegExp(`^(Core|P-core|E-core) ?${num}${m && m[3] ? m[3] : '( T0)?'} (Usage|Utility)`, 'i'));
      const tv = t ? val(t) : null, uv = u ? val(u) : null;
      return h('div', { class: `s-core${i === best ? ' best' : ''}`, style: { background: `linear-gradient(160deg, ${heat(tv ?? 60)}dd, ${heat(tv ?? 60)}55)` }, title: e.label },
        h('div', { class: 'cn' }, (m ? `${m[1].toUpperCase()} ${num}${m[3] ? ' ·' + m[3] : ''}` : e.label).slice(0, 18)),
        h('div', { class: 'ck s-num' }, ((val(e) || 0) / 1000).toFixed(2)),
        h('div', { class: 'ct s-num' }, [tv != null ? `${Math.round(tv)}°C` : null, uv != null ? `${Math.round(uv)}%` : null].filter(Boolean).join(' · ') || 'GHz'),
        uv != null ? h('div', { class: 'ld', style: { width: `${Math.round(uv)}%` } }) : null);
    })),
    h('div', { class: 's-legend' }, 'cool', h('span', { class: 's-ramp' }), 'hot · white bar = load · ★ = fastest core right now'));
}

const GRAPH_COLS = ['#28d7ff', '#ff3fb4', '#9b8cff', '#ffb020', '#2be38a', '#ff7a45'];
function graphCard(list) {
  const box = h('div', { class: 's-card s-box s-graph' });
  const sv = document.createElementNS(NS, 'svg'); sv.setAttribute('class', 's-graphsvg');
  const temps = list.filter((e) => e.kind === 'temp');
  const series = (temps.length ? temps : list).slice(0, 6);
  const draw = () => {
    const W = sv.clientWidth || 600, H = sv.clientHeight || 220;
    const all = series.flatMap((e) => hist(e)); const lo = Math.floor(Math.min(30, ...all) / 10) * 10, hi = Math.ceil(Math.max(100, ...all) / 10) * 10;
    let g = '';
    for (let y = lo; y <= hi; y += 10) { const yy = H - ((y - lo) / (hi - lo)) * (H - 16) - 8; g += `<line x1="34" x2="${W}" y1="${yy}" y2="${yy}" stroke="var(--s-track)"/><text x="0" y="${yy + 4}" font-size="11" fill="var(--s-muted)">${y}</text>`; }
    series.forEach((e, i) => { const v = hist(e); if (v.length < 2) return; const pts = v.map((x, j) => `${(34 + (j * (W - 34)) / 119).toFixed(1)},${(H - ((x - lo) / (hi - lo)) * (H - 16) - 8).toFixed(1)}`).join(' '); g += `<polyline points="${pts}" fill="none" stroke="${GRAPH_COLS[i]}" stroke-width="2.2" stroke-linejoin="round"/>`; });
    sv.innerHTML = g;
  };
  requestAnimationFrame(draw);
  const maxes = series.slice(0, 2).map((e) => `${e.label.split(' ')[0].toUpperCase()} MAX ${fmt(e, Math.max(...hist(e)))}`).join(' · ');
  box.append(h('h2', null, h('span', null, `${temps.length ? 'TEMPS' : 'GRAPH'} · LAST ${Math.round((120 * S.state.settings.liveSeconds) / 60)} MIN`), h('span', { class: 's-num' }, maxes)), sv,
    h('div', { class: 's-gl' }, series.map((e, i) => h('span', null, h('i', { style: { background: GRAPH_COLS[i] } }), e.label))));
  return box;
}

function barRow(e) {
  const v = val(e), l = lvl(v, e);
  return h('div', { class: 's-bar' }, h('span', { title: `${e.dev} · ${e.label}` }, e.label),
    h('div', { class: 's-track' }, h('i', { style: { width: `${(100 * frac(e, v)).toFixed(1)}%`, background: l === 'ok' ? null : COL[l] } })),
    h('b', { class: 's-num', style: { color: l === 'ok' ? null : COL[l] } }, `${fmt(e, v)} ${e.unit}`));
}
function sparkSvg(v, color) {
  if (v.length < 2) return svg('', 300, 60, 's-spark');
  const lo = Math.min(...v), hi = Math.max(...v), r = hi - lo || 1;
  const pts = v.map((x, i) => `${((i * 300) / (v.length - 1)).toFixed(1)},${(56 - ((x - lo) / r) * 52).toFixed(1)}`).join(' ');
  const s = svg(`<polygon points="0,60 ${pts} 300,60" fill="${color}" opacity=".15"/><polyline points="${pts}" fill="none" stroke="${color}" stroke-width="2"/>`, 300, 60, 's-spark');
  s.setAttribute('preserveAspectRatio', 'none');
  return s;
}

// ---- the page -------------------------------------------------------------------------------------------------------
let powHist = [], powMax = 0;
export function mount(ctx) { draw(ctx); }
export function update(topics, ctx) { if (['sensors', 'settings', 'traffic', 'livedata'].some((t) => topics.has(t))) draw(ctx); }

function emptyPanel(st) {
  const why = S.state.halted ? 'Paused. Resume to read the sensors.' : !S.state.settings.liveOn ? 'Live readings are off (Settings > Live counters).'
    : st.error && /cannot find|not find|unable|FileNotFound|No such|could not be found/i.test(st.error) ? 'HWiNFO is not running, or is not sharing its sensors.'
      : st.error ? `HWiNFO could not be read: ${st.error}` : 'Waiting for HWiNFO...';
  return h('div', { class: 's-card s-empty' },
    h('h2', null, why),
    h('ol', null,
      h('li', null, 'Start HWiNFO64 (sensors-only mode is fine) and leave it running.'),
      h('li', null, 'Best: in HWiNFO’s Settings, tick ', h('b', null, 'Shared Memory Support'), '. Every sensor appears here. The free version switches it off after 12 hours; tick it again then.'),
      h('li', null, 'Or: in HWiNFO’s sensor window, open Settings > ', h('b', null, 'HWiNFO Gadget'), ', and tick “Report value in Gadget” for the sensors you want. No time limit, but only those sensors.'),
      h('li', null, 'Frame rate (FPS) shows when RivaTuner Statistics Server runs and HWiNFO reads it.')),
    h('p', null, h('small', null, 'SystemDash only reads what HWiNFO shares. It needs no admin and never changes fans, clocks or voltages.')));
}

function draw(ctx) {
  const st = S.state.sensors;
  const top = h('header', { class: 's-top' },
    h('h1', null, 'SENSOR ', h('span', null, 'PANEL')),
    h('div', { class: 's-chips' },
      h('span', { class: `s-chip ${st.source && !S.state.halted ? 'live' : ''}` }, st.source ? `${st.source} · ${st.names?.length || 0} sensors` : 'HWiNFO not connected'),
      h('span', { class: 's-chip' }, `every ${S.state.settings.liveSeconds} s`),
      h('button', { class: 's-btn hot', type: 'button', disabled: st.names?.length ? null : true, onclick: openEditor }, 'Edit panel')));
  if (!st.source || !st.names?.length || S.state.halted || !S.state.settings.liveOn) { ctx.el.replaceChildren(h('div', { class: 'sens' }, top, emptyPanel(st))); return; }

  const L = layout();
  const by = (w) => [...L.values()].filter((e) => e.w === w);
  const dials = by('dial').slice(0, 3);
  const accents = ['#28d7ff', '#ff3fb4', '#2be38a'];
  const dialRow = h('section', { class: `s-dials n${dials.length}` }, dials.map((d, i) => dialCard(d, by('ring').filter((e) => e.dev === d.dev), by('number').filter((e) => e.dev === d.dev), accents[i])));
  const cores = by('coremap'), graphs = by('graph');
  const autoGraph = graphs.length ? graphs : [...dials, ...by('number').filter((e) => e.kind === 'temp')].slice(0, 4);
  const row2 = h('section', { class: `s-row2 ${cores.length ? '' : 'single'}` }, cores.length ? coreMap(cores, L) : null, autoGraph.length ? graphCard(autoGraph) : null);
  const bars = by('bar');
  const fans = bars.filter((e) => e.kind === 'fan'), other = bars.filter((e) => e.kind !== 'fan');
  // power: the power sensors on the dials (CPU package + GPU board power), as one total
  const pw = [...L.values()].filter((e) => e.kind === 'power' && e.w !== 'hidden' && dials.some((d) => d.dev === e.dev));
  const total = pw.reduce((a, e) => a + (val(e) || 0), 0);
  if (pw.length) { powHist.push(total); if (powHist.length > 120) powHist.shift(); powMax = Math.max(powMax, total); }
  const loose = by('number').filter((e) => !dials.some((d) => d.dev === e.dev));
  const row3 = h('section', { class: 's-row3' },
    fans.length ? h('div', { class: 's-card s-box' }, h('h2', null, 'FANS & PUMP'), fans.map(barRow)) : null,
    other.length ? h('div', { class: 's-card s-box' }, h('h2', null, 'BOARD, MEMORY & DRIVES'), other.map(barRow)) : null,
    pw.length ? h('div', { class: 's-card s-box' }, h('h2', null, h('span', null, `${[...new Set(pw.map((e) => (isCpuDev(e.dev) ? 'CPU' : isGpuDev(e.dev) ? 'GPU' : 'OTHER')))].join(' + ')} POWER`), h('span', { class: 's-num' }, `AVG ${Math.round(powHist.reduce((a, b) => a + b, 0) / (powHist.length || 1))} W`)),
      h('div', { class: 's-big s-num' }, h('b', null, String(Math.round(total))), h('i', null, 'W')), sparkSvg(powHist, '#ffb020'), h('div', { class: 's-gl' }, h('span', null, `Session max ${Math.round(powMax)} W`))) : null,
    loose.length ? h('div', { class: 's-card s-box' }, h('h2', null, 'MORE'), loose.map((e) => h('div', { class: 's-mini wide' }, h('small', null, `${e.label}`), h('b', { class: 's-num' }, fmt(e, val(e))), h('i', null, e.unit)))) : null);
  const alerts = sensorAlerts();
  const chips = h('section', { class: 's-card s-alerts' }, alerts.length ? alerts.map((a) => h('span', { class: `s-al ${a.l}` }, `${a.l === 'ok' ? '✓' : a.l === 'warn' ? '▲' : '■'} ${a.e.label} ${fmt(a.e, a.v)} ${a.e.unit}`)) : h('small', null, 'No limits set. Add them in Edit panel.'));
  ctx.el.replaceChildren(h('div', { class: 'sens' }, top, dials.length ? dialRow : null, row2, row3, chips,
    h('p', { class: 's-note' }, `From ${st.source}. Limits feed the health seat map and the launcher badge. Read-only: nothing changes fans, clocks or voltages.`)));
}

// ---- Edit panel ------------------------------------------------------------------------------------------------------
function openEditor() {
  const L = layout();
  const draft = {};
  L.forEach((e) => { draft[e.k] = { w: e.w, warn: e.warn ?? null, crit: e.crit ?? null }; });
  overlay((close) => {
    const list = h('div', { class: 's-edit-list' });
    const q = h('input', { type: 'search', class: 'tbl-filter s-edit-q', placeholder: 'Search sensors (hot spot, vcore, pump...)', 'aria-label': 'Search sensors' });
    const num = (k, f) => h('input', { type: 'number', step: 'any', class: 's-lim', value: draft[k][f] ?? '', placeholder: f === 'warn' ? 'warn' : 'crit', 'aria-label': `${f === 'warn' ? 'Warning' : 'Critical'} limit`, oninput: (ev) => { draft[k][f] = ev.target.value === '' ? null : Number(ev.target.value); } });
    const paint = () => {
      const t = q.value.trim().toLowerCase();
      const groups = new Map();
      L.forEach((e) => { if (t && !`${e.dev} ${e.label}`.toLowerCase().includes(t)) return; if (!groups.has(e.dev)) groups.set(e.dev, []); groups.get(e.dev).push(e); });
      list.replaceChildren(...[...groups.entries()].map(([dev, rows]) => h('div', null, h('div', { class: 's-edit-dev' }, dev),
        rows.map((e) => h('div', { class: 's-edit-row' },
          h('span', { class: 'n' }, e.label),
          h('span', { class: 'v s-num' }, `${fmt(e, val(e))} ${e.unit}`),
          h('select', { 'aria-label': `Widget for ${e.label}`, onchange: (ev) => { draft[e.k].w = ev.target.value; } }, KINDS.map(([k, label]) => h('option', { value: k, selected: draft[e.k].w === k ? true : null }, label))),
          num(e.k, 'warn'), num(e.k, 'crit'))))));
      if (!groups.size) list.replaceChildren(h('p', null, 'No sensor matches.'));
    };
    q.addEventListener('input', paint);
    paint();
    return h('div', { class: 's-edit' },
      h('h2', null, 'Edit panel'),
      h('p', null, h('small', null, 'Every sensor HWiNFO shares, grouped by device. Pick a widget for each, and optional warning and critical limits (same unit as the value). Dial rings and numbers sit on the dial of the same device.')),
      q, list,
      h('div', { class: 'confirm-row' },
        h('button', { class: 'btn', type: 'button', onclick: () => { if (confirm('Go back to the automatic layout?')) { S.saveSettings({ sensorLayout: null }).then(close).catch(() => {}); } } }, 'Reset to automatic'),
        h('button', { class: 'btn', type: 'button', onclick: close }, 'Cancel'),
        h('button', { class: 'btn primary', type: 'button', onclick: () => { S.saveSettings({ sensorLayout: draft }).then(close).catch((err) => alert(err.message)); } }, 'Save layout')));
  });
}
