// App state and data loading. Views subscribe to topics and re-render. NBADash's store shape (want / refresh /
// notify / subscribe, the failed-request rule, sync, update, pause), with the sports data swapped for check results.
//
// Data keys are check:<id> (check:cpu, check:stability, ...). A saved result is shown at once; a check only runs again
// when the person asks: "Run diagnostics" (every check, the sync), Refresh / Re-check (the open page's checks) or the
// opt-in automatic re-run. Live counters arrive as 'live' events while the open page shows them.
import * as bridge from './bridge.js';

// Pages, in overview order. Each shows one or more checks; live pages also show the live counters.
export const PAGES = [
  { id: 'cpu', title: 'CPU', checks: ['cpu'], live: true, words: 'processor cores threads clock load' },
  { id: 'memory', title: 'Memory', checks: ['memory'], live: true, words: 'ram dimm modules xmp expo page file commit' },
  { id: 'storage', title: 'Storage', checks: ['storage'], live: true, words: 'disk drive ssd nvme free space smart health' },
  { id: 'gpu', title: 'Graphics', checks: ['gpu'], live: true, words: 'gpu video display monitor driver vram' },
  { id: 'network', title: 'Network', checks: ['network'], live: true, words: 'ethernet wifi wi-fi adapter ip dns' },
  { id: 'battery', title: 'Battery', checks: ['battery'], words: 'charge wear capacity laptop' },
  { id: 'os', title: 'Windows & updates', short: 'Windows', checks: ['system', 'updates'], words: 'os build activation bios restart uptime windows update hotfix' },
  { id: 'startup', title: 'Startup & services', short: 'Startup', checks: ['startup', 'services'], words: 'startup apps run tasks services' },
  { id: 'stability', title: 'Stability', checks: ['stability'], words: 'crash blue screen bsod bugcheck whea reboot shutdown wake dump' },
  { id: 'events', title: 'Recent errors', short: 'Errors', checks: ['events'], words: 'event log errors critical' },
  { id: 'devices', title: 'Devices & drivers', short: 'Devices', checks: ['devices', 'drivers'], words: 'device manager drivers signed problem code' },
  { id: 'apps', title: 'Installed apps', short: 'Apps', checks: ['apps'], words: 'programs software installed uninstall' },
  // online: only checked when the person presses Check for updates (never part of Run diagnostics)
  { id: 'software', title: 'Software updates', short: 'Updates', checks: ['software'], online: true, words: 'updates outdated winget uniget upgrade versions cve' },
];
export const page = (id) => PAGES.find((p) => p.id === id);
export const pageOfCheck = (checkId) => PAGES.find((p) => p.checks.includes(checkId));
const SEV = { critical: 0, warning: 1, info: 2 };
export const sevRank = (s) => SEV[s] ?? 3;

export const state = {
  ready: false,
  host: bridge.isHost,
  version: '',
  checksList: [],           // [{ id, title, source, saved }] from the backend
  results: new Map(),       // check id -> result { id, title, at, ms, facts, sections, issues, unavailable, extra }
  limits: {},
  settings: { theme: 'system', updateCheck: true, liveOn: true, liveSeconds: 2, autoRun: false, autoAck: false, autoRunMinutes: 60 },
  live: { ok: true, at: 0, error: '' },
  liveNow: null,            // the latest live reading
  liveHist: [],             // the last 90 readings, oldest first
  liveOn: false,            // the open page asked for live counters
  sync: { running: false, lastRun: null, text: '', pct: 0, exitCode: null, summary: '', finishedAt: 0 },
  update: { phase: 'idle', info: null, pct: 0, text: '', error: '', quiet: false, note: null },
  halted: false,
  hostError: '',
  // HWiNFO sensors (Sensors page): names arrive now and then, values every reading; hist keeps 120 readings per sensor
  sensors: { source: '', error: '', names: [], v: [], sig: '', at: 0, hist: new Map() },
  sensorIssues: [],         // sensors past their limits (from views/sensors.js), shown with the other issues
  sensorSeats: [],          // sensors with limits, for the seat map
};

// ---- requests and the failed-request rule (NBADash's) -----------------------------------------------------
// Every key the open page asked for is remembered, so Refresh (F5) can ask again. A key that failed is NOT asked for
// again when the page redraws: it waits for Refresh.
const req = new Map();            // key -> { loading, error, done }
let routeKeys = new Set();
export const newRoute = () => { routeKeys = new Set(); };
export const keyError = (key) => req.get(key)?.error || '';
export const keyLoading = (key) => !!req.get(key)?.loading;
async function want(key, { force = false, cacheOnly = false } = {}) {
  routeKeys.add(key);
  const r = req.get(key);
  if (!force && r && (r.loading || r.error || r.done)) return;
  req.set(key, { loading: true, error: '', done: false });
  notify('checks');
  try {
    const answer = await bridge.request('data.get', { key, force, cacheOnly });
    if (answer === 'missing') req.set(key, { loading: false, error: '', done: true });
    if (answer === 'missing' || answer === 'busy') notify('checks');
  } catch (e) { req.set(key, { loading: false, error: e.message, done: false }); notify('checks'); }
}
// What a page shows: its saved results (never runs a check by itself).
export const loadChecks = (ids) => ids.forEach((id) => want(`check:${id}`));
export const loadAll = () => state.checksList.forEach((c) => want(`check:${c.id}`, { cacheOnly: true }));
// Refresh / Re-check: run the open page's checks again (failed ones included). On the overview: every check.
export async function refresh(ids) {
  if (state.halted) throw new Error('Diagnostics are paused. Resume first.');
  const list = ids && ids.length ? ids : null;
  return runChecks(list);
}
export const loading = () => state.sync.running || [...routeKeys].some((k) => req.get(k)?.loading);

// ---- change notification (NBADash's) ----------------------------------------------------------------------
const subs = new Set();
let queued = new Set();
let raf = 0;
export function subscribe(fn) { subs.add(fn); return () => subs.delete(fn); }
export function notify(...topics) {
  topics.forEach((t) => queued.add(t));
  if (raf) return;
  raf = requestAnimationFrame(() => {
    const t = queued; queued = new Set(); raf = 0;
    subs.forEach((fn) => { try { fn(t); } catch (e) { console.error(e); } });
  });
}

// ---- results -----------------------------------------------------------------------------------------------
export const result = (id) => state.results.get(id) || null;
export const checkTitle = (id) => state.checksList.find((c) => c.id === id)?.title || id;
export function allIssues() {
  const out = [];
  state.results.forEach((r) => (r.issues || []).forEach((i) => out.push({ ...i, check: r.id })));
  state.sensorIssues.forEach((i) => out.push(i));
  return out.sort((a, b) => sevRank(a.sev) - sevRank(b.sev));
}
export function issueCounts(ids) {
  const n = { critical: 0, warning: 0, info: 0 };
  state.results.forEach((r) => { if (!ids || ids.includes(r.id)) (r.issues || []).forEach((i) => { if (i.sev in n) n[i.sev]++; }); });
  if (!ids) state.sensorIssues.forEach((i) => { if (i.sev in n) n[i.sev]++; });
  return n;
}
// When the newest of these checks ran (ms), or 0.
export function checkedAt(ids) {
  let t = 0;
  (ids || [...state.results.keys()]).forEach((id) => { const r = state.results.get(id); const at = r ? Date.parse(r.at) : 0; if (at > t) t = at; });
  return t;
}
export const anyResults = () => state.results.size > 0;

function onData(d) {
  if (!d.ok) {
    req.set(d.key, { loading: false, error: d.error, done: false });
    notify('checks');
    return;
  }
  req.set(d.key, { loading: false, error: '', done: true });
  const id = d.key.slice(6);
  const body = d.body || {};
  ['facts', 'sections', 'issues', 'unavailable'].forEach((k) => { body[k] = Array.isArray(body[k]) ? body[k] : body[k] ? [body[k]] : []; });
  body.sections.forEach((s) => { s.rows = Array.isArray(s.rows) ? s.rows : s.rows ? [s.rows] : []; s.cols = Array.isArray(s.cols) ? s.cols : s.cols ? [s.cols] : []; });
  if (!body.at) body.at = d.at;
  state.results.set(id, body);
  const at = Date.parse(body.at) || Date.now();
  if (at > state.live.at) state.live = { ok: true, at, error: '' };
  notify('checks', 'live');
}

function onLive(d) {
  if (!d) return;
  state.liveNow = d;
  state.liveHist.push(d);
  if (state.liveHist.length > 90) state.liveHist.shift();
  notify('livedata');
}
// The open page shows live counters and/or sensors (or not): the backend only reads them while asked.
export function setLiveWanted(on, sensors = false) {
  state.liveOn = !!on || !!sensors;
  if (!on) { state.liveHist = []; state.liveNow = null; }
  state.sensorsOn = !!sensors;
  bridge.request('live.want', { on: !!on, sensors: !!sensors }).catch(() => {});
}
let sensorHook = null;
export const onSensorReading = (fn) => { sensorHook = fn; };
function onSensors(d) {
  const s = state.sensors;
  s.source = d.source || ''; s.error = d.error || ''; s.at = Date.now();
  if (Array.isArray(d.names)) { s.names = d.names; s.sig = d.sig; }
  const v = Array.isArray(d.v) ? d.v : [];
  // the sensor list changed (HWiNFO restarted, sensors added): ask for the names again
  if (d.sig && s.sig && d.sig !== s.sig && !d.names) { bridge.request('live.want', { on: false, sensors: true }).catch(() => {}); return; }
  s.v = v;
  s.names.forEach((n, i) => { if (v[i] == null) return; let a = s.hist.get(n.k); if (!a) { a = []; s.hist.set(n.k, a); } a.push(v[i]); if (a.length > 120) a.shift(); });
  if (sensorHook) sensorHook();
  notify('sensors');
}

// ---- runs (the sync) ------------------------------------------------------------------------------------------
export async function runChecks(ids) {
  const r = await bridge.request('sync.run', ids ? { ids } : {});
  if (r && r.started) {
    (ids || state.checksList.filter((c) => !c.online).map((c) => c.id)).forEach((id) => { const k = `check:${id}`; routeKeys.add(k); req.set(k, { loading: true, error: '', done: false }); });
    state.sync = { ...state.sync, running: true, pct: 0, text: 'Starting...', cancelled: false, ids: ids || null };
    notify('sync', 'checks');
  } else if (r && r.busy) throw new Error('Diagnostics are already running.');
  return r;
}
export const runAll = () => runChecks(null);
export const cancelRun = () => bridge.request('sync.cancel').catch(() => {});
function onSync(d) {
  const wasRunning = state.sync.running;
  state.sync = { ...state.sync, ...d };
  if (wasRunning && d.running === false) {
    state.sync.finishedAt = Date.now();
    req.forEach((v) => { if (v.loading) v.loading = false; });
  }
  if (d.auto && d.running) loadAll();
  notify('sync', 'checks');
}

// ---- app updates (NBADash's) ------------------------------------------------------------------------------------
function onUpdate(d) {
  const u = state.update;
  if (d.running) {
    u.phase = d.action === 'Stage' ? 'downloading' : 'checking';
    u.pct = d.pct || 0; u.text = d.text || '';
  } else {
    const r = d.result || {};
    u.pct = 0; u.text = ''; u.error = '';
    if (r.status === 'error') { u.phase = 'error'; u.error = r.error || 'The update did not finish.'; }
    else { u.phase = r.status || 'idle'; u.info = r; }
  }
  notify('update');
}
export async function checkUpdate({ quiet = false } = {}) {
  const u = state.update;
  if (u.phase === 'checking' || u.phase === 'downloading') return;
  u.quiet = quiet; u.phase = 'checking'; u.error = ''; u.pct = 0; u.text = 'Asking GitHub for the latest release...';
  notify('update');
  try {
    const started = await bridge.request('update.check');
    if (started === false) { u.phase = u.info?.status === 'available' ? 'available' : 'idle'; notify('update'); }
  } catch (e) { u.phase = 'error'; u.error = e.message; notify('update'); }
}
export async function downloadUpdate() {
  const u = state.update;
  u.quiet = false; u.phase = 'downloading'; u.pct = 0; u.text = 'Starting...'; notify('update');
  try { await bridge.request('update.stage'); } catch (e) { u.phase = 'error'; u.error = e.message; notify('update'); }
}
export async function cancelUpdate() {
  try { await bridge.request('update.cancel'); } catch { /* ignore */ }
  state.update.phase = state.update.info?.status === 'available' ? 'available' : 'idle';
  notify('update');
}
export async function installUpdate() {
  try { await bridge.request('update.apply'); } catch (e) { state.update.phase = 'error'; state.update.error = e.message; notify('update'); }
}
export const updateReady = () => state.update.phase === 'available' || state.update.phase === 'staged';

// ---- theme, glass, settings, pause ----------------------------------------------------------------------------
// In DashLauncher the launcher's theme wins; standalone, the dash's own setting.
export const inLauncher = () => state.hostMode === 'launcher';
export function applyTheme() {
  document.documentElement.dataset.theme = (inLauncher() && state.hostTheme) ? state.hostTheme : (state.settings.theme || 'system');
  // Glass (DashLauncher 0.14+): only in the launcher, removed when off or missing (older launchers and standalone).
  const root = document.documentElement;
  if (inLauncher() && state.hostGlass) { root.dataset.glass = '1'; root.style.setProperty('--frost', String(Math.max(0, Math.min(1, Number(state.hostFrost ?? 0.6))))); }
  else { delete root.dataset.glass; root.style.removeProperty('--frost'); }
  notify('theme');
}
function takeSnapshot(snap) {
  if (!snap) return;
  state.settings = { ...state.settings, ...(snap.settings || {}) };
  state.halted = !!snap.halted;
  state.hostError = snap.error || '';
}
// The live status button: same as the launcher's kill switch, started from inside the dash.
export async function stopTraffic() { takeSnapshot(await bridge.request('traffic.stop')); req.forEach((v) => { v.loading = false; }); state.liveNow = null; notify('traffic', 'livedata', 'checks'); }
export async function resumeTraffic() { takeSnapshot(await bridge.request('traffic.resume')); state.live = { ...state.live, error: '' }; notify('traffic'); }
export async function saveSettings(patch, ack = false) {
  Object.assign(state.settings, patch);
  if ('theme' in patch) applyTheme();
  notify('settings');
  for (const [key, value] of Object.entries(patch)) {
    try { takeSnapshot(await bridge.request('settings.set', { key, value, ack })); } catch (e) { console.warn(e.message); throw e; }
  }
  notify('settings');
}
export async function clearSaved() {
  await bridge.request('cache.clear');
  state.results.clear(); req.clear();
  state.checksList.forEach((c) => { c.saved = false; });
  notify('checks');
}

export async function init() {
  await bridge.ready();
  const info = await bridge.request('init');
  takeSnapshot(info);
  state.version = info.version || '';
  state.update.note = info.updateNote || null;
  state.hostMode = info.mode || 'standalone';
  state.hostTheme = info.theme || '';
  state.hostGlass = !!info.glass; state.hostFrost = info.frost;     // from init: right at start-up
  state.checksList = Array.isArray(info.checks) ? info.checks : [];
  state.limits = info.limits || {};
  state.analystInfo = info.analyst || null;
  if (info.running) state.sync = { ...state.sync, running: true, text: 'Running...' };
  applyTheme();

  // host events (dash contract): launcher theme and glass, tab shown again, kill switch
  bridge.on('host.theme', (d) => { state.hostTheme = (d && d.theme) || ''; state.hostGlass = !!(d && d.glass); state.hostFrost = d && d.frost; applyTheme(); });
  bridge.on('host.visible', () => notify('visible'));
  bridge.on('host.hidden', () => { state.liveNow = null; notify('hidden', 'livedata'); });
  bridge.on('traffic', (d) => { state.halted = !!(d && d.stopped); if (state.halted) state.liveNow = null; notify('traffic', 'livedata'); });
  bridge.on('data', onData);
  bridge.on('live', onLive);
  bridge.on('sensors', onSensors);
  bridge.on('sync', onSync);
  bridge.on('update', onUpdate);

  state.ready = true;
  loadAll();
  if (state.host && state.settings.updateCheck && !state.update.note) setTimeout(() => checkUpdate({ quiet: true }), 4000);
  return state;
}
