// Analyst (the opt-in AI agent): its state on the page and the requests to the backend. Kept apart from store.js so
// SystemDash works exactly as before when the Analyst is off, disabled (kill switch) or not part of the version.
import * as bridge from './bridge.js';
import { notify } from './store.js';

export const A = {
  st: { loaded: false },        // from the backend: loaded, disabled, killed, on, ack, hasKey, keyHint, model, models, review, busy, sid
  sessions: [],                 // newest first: { id, kind, question, started, finished, status, answer, error, findings, plans, runbooks, steps, usage }
  sessionsLoaded: false,
  live: new Map(),              // sid -> steps arriving while it works
};

export const loaded = () => !!A.st.loaded && !A.st.killed;
export const ready = () => loaded() && !!A.st.on && !!A.st.hasKey;
export const statusText = () => (!A.st.loaded ? (A.st.disabled ? 'Disabled' : 'Not available') : A.st.killed ? 'Disabled'
  : !A.st.on ? 'Off' : !A.st.hasKey ? 'Needs a key' : A.st.busy ? 'Working' : 'Ready');

function upsert(s) {
  const i = A.sessions.findIndex((x) => x.id === s.id);
  if (i >= 0) A.sessions[i] = s; else A.sessions.unshift(s);
  A.sessions.sort((a, b) => String(b.started).localeCompare(String(a.started)));
}
function onEvent(d) {
  if (!d) return;
  if (d.type === 'step') {
    const l = A.live.get(d.sid) || [];
    l.push(d.text); A.live.set(d.sid, l);
    A.st.busy = true; A.st.sid = d.sid;
  } else if (d.type === 'session' && d.session) {
    upsert(d.session);
    if (d.session.status !== 'working') { A.st.busy = false; A.st.sid = ''; A.live.delete(d.session.id); }
  }
  notify('analyst');
}

export function initAnalyst(info) {
  A.st = info || { loaded: false };
  bridge.on('analyst', onEvent);
  notify('analyst');
}
const take = (st) => { if (st && typeof st === 'object') A.st = { ...A.st, ...st }; notify('analyst'); return A.st; };
export const refreshStatus = async () => take(await bridge.request('analyst.status'));
export async function loadSessions() {
  if (!loaded()) return;
  const list = await bridge.request('analyst.sessions');
  A.sessions = Array.isArray(list) ? list : list ? [list] : [];
  A.sessionsLoaded = true;
  notify('analyst');
}
export const enable = (ack) => bridge.request('analyst.enable', { ack }).then(take);
export const turnOff = () => bridge.request('analyst.off').then(take);
export const setKey = (key) => bridge.request('analyst.key.set', { key }).then(take);
export const clearKey = () => bridge.request('analyst.key.clear').then(take);
export const setModel = (model) => bridge.request('analyst.model', { model }).then(take);
export const setAutoReview = (on, ack) => bridge.request('analyst.review.auto', { on, ack }).then(take);
// Kill switch: stop now, send nothing more, and do not load the AI code again until re-enabled.
export const kill = () => bridge.request('analyst.kill', { confirmed: true }).then((st) => { A.st = { ...st }; A.sessions = []; A.sessionsLoaded = false; notify('analyst'); return A.st; });
export const reenable = () => bridge.request('analyst.reenable').then((st) => { A.st = { ...A.st, ...st }; notify('analyst'); return A.st; });
export const cancel = () => bridge.request('analyst.cancel').then(() => notify('analyst'));

async function start(cmd, args) {
  const r = await bridge.request(cmd, args);
  A.st.busy = true; A.st.sid = r?.sid || '';
  notify('analyst');
  return A.st.sid;
}
export const ask = (question, context = '') => start('analyst.ask', { question, context });
export const review = () => start('analyst.review', {});

// From an issue anywhere on the dashboard: open the Analyst page and ask about it.
export function diagnose(issue) {
  location.hash = '#/analyst';
  const ctx = `${issue.check || ''} check, ${issue.sev}: ${issue.text}${issue.hint ? ` (${issue.hint})` : ''}`;
  return ask(`Diagnose this: ${issue.text}`, ctx);
}
