// Health seat map: a hemicycle like a parliament seat chart. One seat per thing SystemDash tests: green = fine,
// yellow = warning, red = problem. Greens fill from the left, then yellow, then red, so the share of each reads at a
// glance. Labels follow the usual monitoring terms (Healthy / Warning / Critical, as in Nagios, SCOM and Azure).
// Hover a seat for what it is; click it to open its page.
import * as S from './store.js';
import { h } from './util.js';

// What each check tests. A rule turns yellow or red when one of the check's issues matches it; info issues stay green
// (worth knowing, not a fault). An issue that matches no rule gets a seat of its own, so nothing is ever hidden.
const byCalc = (...keys) => (i) => keys.includes(i.c);
const byText = (re) => (i) => re.test(i.text);
const RULES = {
  system: [['Uptime', byCalc('uptime')], ['Restart pending', byCalc('reboot')], ['Activation', byText(/activated/i)], ['BIOS age', byText(/BIOS/)]],
  cpu: [['Processor', () => false]],
  memory: [['Memory use', byCalc('memuse')], ['Memory speed', byCalc('memspeed')], ['Matched modules', byText(/not all the same/i)]],
  storage: [['Disk health', byCalc('diskhealth')], ['SMART', byCalc('smart')]],      // plus one seat per drive (free space)
  gpu: [['Graphics adapter', byText(/status/i)], ['Graphics driver age', byText(/driver is from/i)]],
  network: [['Network connected', byText(/no physical network/i)], ['Wi-Fi signal', byCalc('wifisignal')]],
  battery: [['Battery wear', byCalc('batwear')]],
  updates: [['Updates installing', byText(/failed/i)], ['Updates recent', byText(/no update has installed/i)], ['Windows patched', byCalc('patchtuesday')]],
  startup: [['Startup apps', byCalc('startupcount')]],
  services: [['Services', byCalc('svcexit')]],
  stability: [['Crashes', byCalc('crash')], ['Stop codes', byCalc('varied')], ['Hardware errors', byCalc('whea')], ['Display driver', byCalc('tdr')]],
  events: [['Event log', () => false]],
  devices: [['Devices', byCalc('devcode')]],
  drivers: [['Driver signatures', byCalc('signed')], ['Driver age', byCalc('drvage')]],
  apps: [],
  software: [['Software up to date', byCalc('swupdates')], ['Known exploited', byCalc('kev')], ['WinGet set up', byCalc('wingetterms')]],
};
const COLOR = { critical: 'red', warning: 'yellow', info: 'green', '': 'green' };
const RANK = { green: 0, yellow: 1, red: 2 };

// Every seat: { color, label, page }
export function seats() {
  const out = [];
  S.state.results.forEach((r, id) => {
    if (id === 'battery' && r.extra?.present === false) return;
    const pg = S.pageOfCheck(id)?.id;
    const issues = (r.issues || []).slice();
    const used = new Set();
    const worst = (list) => list.reduce((w, i) => (S.sevRank(i.sev) < S.sevRank(w) ? i.sev : w), '');
    // storage: a seat per drive, coloured by its free space
    if (id === 'storage') {
      const lim = S.state.limits || {};
      (r.extra?.drives || []).forEach((d) => {
        const hit = issues.filter((i) => i.c === 'freepct' && i.text.startsWith(d.drive));
        hit.forEach((i) => used.add(i));
        const sev = worst(hit) || (d.freePct < (lim.diskCritPct ?? 5) ? 'critical' : d.freePct < (lim.diskWarnPct ?? 15) ? 'warning' : '');
        out.push({ color: COLOR[sev], label: `${d.drive} free space: ${d.freePct}%`, page: pg });
      });
    }
    for (const [label, match] of RULES[id] || []) {
      const hit = issues.filter((i) => !used.has(i) && match(i));
      hit.forEach((i) => used.add(i));
      const sev = worst(hit);
      out.push({ color: COLOR[sev], label: hit.length ? `${label}: ${hit[0].text}` : `${label}: Healthy`, page: pg });
    }
    issues.filter((i) => !used.has(i)).forEach((i) => out.push({ color: COLOR[i.sev], label: i.text, page: pg }));
  });
  // sensors with limits, as last read on the Sensors page
  S.state.sensorSeats.forEach((s) => out.push(s));
  return out;
}

// Seat positions for a hemicycle of n seats: rows of growing radius, seats per row in proportion to the row's length,
// then every position sorted by angle (left to right) so colours form wedges, as in a parliament chart.
function layout(n, rows) {
  const r0 = 0.42, r1 = 1;
  const radii = Array.from({ length: rows }, (_, i) => r0 + ((r1 - r0) * i) / Math.max(1, rows - 1));
  const total = radii.reduce((a, b) => a + b, 0);
  const counts = radii.map((r) => Math.max(1, Math.round((n * r) / total)));
  let diff = n - counts.reduce((a, b) => a + b, 0);
  for (let i = rows - 1; diff !== 0; i = (i - 1 + rows) % rows) { if (diff > 0) { counts[i]++; diff--; } else if (counts[i] > 1) { counts[i]--; diff++; } }
  const pts = [];
  radii.forEach((r, ri) => {
    const c = counts[ri];
    for (let k = 0; k < c; k++) {
      const a = Math.PI * (c === 1 ? 0.5 : k / (c - 1));       // 0 = left end, PI = right end
      pts.push({ x: -Math.cos(a) * r, y: Math.sin(a) * r, a, r });
    }
  });
  return pts.sort((p, q) => p.a - q.a || q.r - p.r);
}

export function seatMap({ width = 340 } = {}) {
  const list = seats().sort((a, b) => RANK[a.color] - RANK[b.color]);
  const n = list.length;
  const wrap = h('div', { class: 'seatmap' });
  if (!n) return wrap;
  const rows = n <= 12 ? 2 : n <= 30 ? 3 : n <= 60 ? 4 : 5;
  const pts = layout(n, rows);
  // seat size: as big as the tightest row allows
  const R = width / 2 - 16;
  const perRow = {};
  pts.forEach((p) => { perRow[p.r] = (perRow[p.r] || 0) + 1; });
  const tight = Math.min(...Object.entries(perRow).map(([r, c]) => (Math.PI * Number(r) * R) / Math.max(1, c - 1)), ((1 - 0.42) * R) / Math.max(1, rows - 1));
  const rad = Math.max(3, Math.min(14, tight * 0.42));
  const hgt = R + 2 * rad + 8;
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  svg.setAttribute('viewBox', `0 0 ${width} ${hgt}`); svg.setAttribute('width', width); svg.setAttribute('height', hgt);
  svg.setAttribute('role', 'img');
  const n3 = { green: 0, yellow: 0, red: 0 }; list.forEach((s) => n3[s.color]++);
  svg.setAttribute('aria-label', `Health: ${n3.green} healthy, ${n3.yellow} warning, ${n3.red} critical`);
  pts.forEach((p, i) => {
    const s = list[i];
    const c = document.createElementNS(ns, 'circle');
    c.setAttribute('cx', (width / 2 + p.x * R).toFixed(1)); c.setAttribute('cy', (hgt - rad - 4 - p.y * R).toFixed(1)); c.setAttribute('r', rad.toFixed(1));
    c.setAttribute('class', `seat seat-${s.color}`);
    const t = document.createElementNS(ns, 'title'); t.textContent = s.label; c.append(t);
    if (s.page) c.addEventListener('click', () => { location.hash = s.page === 'sensors' ? '#/sensors' : `#/p/${s.page}`; });
    svg.append(c);
  });
  // the big number in the middle: problems + warnings, or a tick when all is well
  const mid = document.createElementNS(ns, 'text');
  mid.setAttribute('x', width / 2); mid.setAttribute('y', hgt - rad - 6); mid.setAttribute('text-anchor', 'middle');
  mid.setAttribute('class', `seat-mid ${n3.red ? 'red' : n3.yellow ? 'yellow' : 'green'}`);
  mid.textContent = `${n3.green}/${n}`;
  svg.append(mid);
  wrap.append(svg, h('div', { class: 'seat-legend' },
    h('span', null, h('i', { class: 'seat-key green' }), `${n3.green} Healthy`),
    h('span', null, h('i', { class: 'seat-key yellow' }), `${n3.yellow} Warning`),
    h('span', null, h('i', { class: 'seat-key red' }), `${n3.red} Critical`)));
  return wrap;
}
