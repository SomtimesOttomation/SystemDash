// SystemDash page shell. From NBADash's app.js (the gold standard): routing, the run progress strip (NBADash's sync
// strip), the live-status pause switch, the kill-switch bar, the version button, the hidden traffic counter and the
// navigation bar. Pages: #/ (overview) and #/p/<page> (detail).
import * as S from './store.js';
import { h, ago } from './util.js';
import { initSearch } from './views/psearch.js';
import * as home from './views/home.js';
import * as detail from './views/detail.js';
import * as sensors from './views/sensors.js';
import * as analystView from './views/analyst.js';
import * as AN from './analyst.js';
import { loadVerdicts } from './cve.js';
import { openSettings } from './views/settings.js';
import { openTraffic } from './views/traffic.js';
import { openUpdate } from './views/update.js';
import { installCalcTips } from './formulas.js';

const $ = (s) => document.querySelector(s);
const view = $('#view');
let current = null; // { mod, ctx, cleanup, page }

export function toast(msg) {
  const t = h('div', { class: 'toast' }, msg);
  $('#toasts').append(t);
  setTimeout(() => t.remove(), 3500);
}

function route() {
  const hash = location.hash.replace(/^#\/?/, '');
  const [name, arg] = hash.split('/');
  const isPage = name === 'p' && S.page(decodeURIComponent(arg || ''));
  const isSensors = name === 'sensors';
  const isAnalyst = name === 'analyst' && AN.A.st.loaded;
  const mod = isAnalyst ? analystView : isSensors ? sensors : isPage ? detail : home;
  const routeName = isAnalyst ? 'analyst' : isSensors ? 'sensors' : isPage ? decodeURIComponent(arg) : 'home';
  document.querySelectorAll('#nav a, #btn-home').forEach((a) => a.classList.toggle('active', a.dataset.route === routeName));
  current?.cleanup?.();
  view.replaceChildren();
  S.newRoute();
  const ctx = { el: view, arg: isPage ? decodeURIComponent(arg) : '' };
  current = { mod, ctx, cleanup: mod.mount(ctx), page: routeName };
  // live counters: only the overview and pages that show them ask for them
  S.setLiveWanted(isSensors || isAnalyst ? false : isPage ? !!S.page(ctx.arg)?.live : true, isSensors);
  window.scrollTo(0, 0);
}
const openChecks = () => (current?.page === 'analyst' ? [] : current?.page && current.page !== 'home' ? S.page(current.page)?.checks || [] : null);
// The Analyst's tab in the navigation bar: only when it is part of this version and not switched off by the kill switch.
function analystNav() { const a = $('#nav-analyst'); if (a) a.hidden = !AN.loaded(); }

function themeIcon() {
  const t = S.state.settings.theme;
  $('#btn-theme').textContent = t === 'dark' ? '☾' : t === 'light' ? '☀' : '◐';
  $('#btn-theme').title = `Theme: ${t} (click to change)`;
}

// ---- updates: one quiet nudge when the startup check finds something; the version chip carries the rest
let nudged = '';
function updateToast() {
  const u = S.state.update;
  if (u.phase === 'available' && u.quiet && nudged !== u.info?.latest) { nudged = u.info.latest; toast(`Version ${u.info.latest} is available. Click the version number to update.`); }
}

// ---- run progress strip (NBADash's sync strip) --------------------------------------------------------------
let lastRunning = false;
function syncBar() {
  const bar = $('#syncbar'), sy = S.state.sync;
  const fill = bar.querySelector('.syncbar-fill'), txt = bar.querySelector('.syncbar-text');
  if (sy.running) {
    bar.hidden = false; bar.classList.remove('fail');
    bar.classList.toggle('indeterminate', !sy.pct);
    fill.style.width = `${sy.pct || 0}%`;
    txt.textContent = `Running diagnostics · ${sy.pct ? sy.pct + '% · ' : ''}${sy.text || ''}`;
  } else if (lastRunning) {
    const ok = sy.exitCode === 0 || sy.exitCode == null;
    bar.classList.remove('indeterminate'); bar.classList.toggle('fail', !ok);
    fill.style.width = '100%';
    txt.textContent = sy.cancelled ? 'Diagnostics stopped' : `Diagnostics finished${sy.summary ? ' · ' + sy.summary : ''}`;
    toast(txt.textContent);
    setTimeout(() => { if (!S.state.sync.running) bar.hidden = true; }, 6000);
  }
  lastRunning = !!sy.running;
  $('#btn-refresh').classList.toggle('spin', !!sy.running);
}

// Live status (NAVBAR-SPEC order): Paused > Problem > "Live" while counters run > "Checked 2 min ago".
// A tool dash has no live events, so the red blinking "on" state is never used.
function liveStatus() {
  const el = $('#live-status');
  const halted = !!S.state.halted;
  const err = S.state.hostError;
  const liveRunning = !halted && S.state.liveOn && S.state.settings.liveOn && !!S.state.liveNow;
  el.className = `live-status np-live ${err && !halted ? 'err' : ''} ${halted ? 'halted' : ''}`;
  el.setAttribute('aria-pressed', halted ? 'true' : 'false');
  const at = S.checkedAt();
  el.textContent = halted ? 'Paused' : err ? 'Problem' : S.state.sync.running ? 'Checking...' : liveRunning ? `Live · checked ${at ? ago(at) : 'never'}` : at ? `Checked ${ago(at)}` : 'Not checked yet';
  el.title = halted ? 'Diagnostics and live counters are paused. Click to resume.' : `${err ? `${err}\n` : ''}Click to pause diagnostics and live counters`;
}

// secret: five clicks on the brand within 3 seconds opens the traffic panel; otherwise it goes home
let clicks = [];
$('#brand').addEventListener('click', () => {
  const now = Date.now();
  clicks = clicks.filter((t) => now - t < 3000).concat(now);
  if (clicks.length >= 5) { clicks = []; openTraffic(); } else if (clicks.length === 1) location.hash = '#/';
});

$('#btn-theme').addEventListener('click', () => {
  const order = ['system', 'light', 'dark'];
  const next = order[(order.indexOf(S.state.settings.theme) + 1) % 3];
  S.saveSettings({ theme: next });
});
// Back: the page's own history (every view is a #/ route). Also Alt+Left and the mouse's back button.
let navDepth = 0;
window.addEventListener('hashchange', () => { navDepth++; });
const goBack = () => { if (navDepth > 0) { navDepth -= 2; history.back(); } else location.hash = '#/'; };
$('#btn-fwd').addEventListener('click', () => history.forward());
document.addEventListener('keydown', (e) => { if (e.altKey && e.key === 'ArrowRight') { e.preventDefault(); history.forward(); } });
window.addEventListener('mouseup', (e) => { if (e.button === 4) { e.preventDefault(); history.forward(); } });
$('#btn-back').addEventListener('click', goBack);
document.addEventListener('keydown', (e) => { if (e.altKey && e.key === 'ArrowLeft') { e.preventDefault(); goBack(); } });
window.addEventListener('mouseup', (e) => { if (e.button === 3) { e.preventDefault(); goBack(); } });
$('#btn-settings').addEventListener('click', openSettings);
// Live status doubles as a pause switch: one click stops runs and live counters until clicked again.
$('#live-status').addEventListener('click', () => (S.state.halted ? S.resumeTraffic() : S.stopTraffic()).catch((e) => toast(e.message)));
$('#btn-version').addEventListener('click', openUpdate);

// Kill switch (DashLauncher) and pause: a bar until the person resumes.
function haltBar() {
  const b = $('#haltbar');
  b.hidden = !S.state.halted;
  if (!S.state.halted) { b.replaceChildren(); return; }
  b.replaceChildren(h('span', null, 'Diagnostics stopped. SystemDash will not run checks or read live counters until you resume.'),
    h('button', { class: 'btn primary', type: 'button', onclick: () => S.resumeTraffic().catch((e) => toast(e.message)) }, 'Resume'));
}

function versionChip() {
  const b = $('#btn-version'), u = S.state.update;
  b.textContent = S.state.version ? `v${S.state.version}` : '';
  b.hidden = !S.state.version;
  b.classList.toggle('has-update', S.updateReady());
  b.title = u.phase === 'available' ? `Version ${u.info?.latest} is available` : u.phase === 'staged' ? 'Update downloaded: click to install' : 'Check for updates';
}
// Refresh (F5): the open page's checks again; on the overview, every check. Spins while the run lasts.
$('#btn-refresh').addEventListener('click', async () => {
  if (S.state.sync.running) return;
  const ids = openChecks();
  if (ids && !ids.length) return;            // the Sensors page refreshes itself
  try { await S.refresh(ids); } catch (e) { toast(e.message); }
});
document.addEventListener('keydown', (e) => { if (e.key === 'F5') { e.preventDefault(); $('#btn-refresh').click(); } });

// Sensors: limits are checked on every reading (badge, seat map, issue list)
S.onSensorReading(() => sensors.reportAlerts());

// Search: views/psearch.js (NBADash's: ghost completion, "/" to focus, Esc to clear).
initSearch();

S.subscribe((topics) => {
  if (topics.has('theme') || topics.has('settings')) themeIcon();
  if (topics.has('traffic')) haltBar();
  if (['traffic', 'settings', 'checks', 'live', 'livedata', 'sync'].some((t) => topics.has(t))) liveStatus();
  if (topics.has('sync')) syncBar();
  if (topics.has('update')) { versionChip(); updateToast(); }
  if (topics.has('analyst')) analystNav();
  current?.mod.update?.(topics, current.ctx);
});
setInterval(liveStatus, 15000);

window.addEventListener('hashchange', route);
S.init().then(() => {
  AN.initAnalyst(S.state.analystInfo);
  loadVerdicts();
  analystNav();
  if (S.inLauncher()) $('#btn-theme').hidden = true;      // the launcher owns the theme
  haltBar();
  themeIcon(); liveStatus(); route(); versionChip(); installCalcTips(); syncBar();
  const n = S.state.update.note;
  if (n) toast(n.ok ? `Updated to v${n.to}.` : `The update to v${n.to} did not work (${n.reason || 'unknown reason'}). v${n.from} was restored.`);
}).catch((e) => {
  view.replaceChildren(h('div', { class: 'empty' }, h('h3', null, 'Could not start'), h('p', null, e.message)));
});
