// Analyst page (#/analyst): ask a question or run a health review, watch it work, then read its findings with the
// evidence, Runbooks (manual steps) and the remediations it proposes.
import { h, ago } from '../util.js';
import * as AN from '../analyst.js';
import { openSettings } from './settings.js';
import { planCard, findingStatus, recordsPanel, draftsPanel, loadRemediation } from '../remediation.js';

const KIND = { review: 'Health review', ask: 'Question' };
const FSTAT = { open: ['Open', 'st-open'], pending: ['Remediation pending', 'st-pending'], remediated: ['Remediated', 'st-done'], verified: ['Verified', 'st-verified'],
  recurred: ['Recurred', 'st-bad'], dismissed: ['Dismissed', 'st-dismissed'], runbook: ['Runbook', 'st-open'] };
const SEVL = { critical: 'Critical', warning: 'Warning', info: 'Info', cleared: 'Cleared' };

// redraws keep what the person opened and typed
const openEv = new Set();
let askEl = null;

const statusChip = (key) => { const [t, c] = FSTAT[key] || FSTAT.open; return h('span', { class: `chip an-st ${c}` }, t); };

function copyBtn(cmd) {
  return h('button', { class: 'btn an-copy', type: 'button', title: 'Copy the command', onclick: async (e) => {
    try { await navigator.clipboard.writeText(cmd); e.target.textContent = 'Copied'; setTimeout(() => { e.target.textContent = 'Copy'; }, 1500); } catch (err) { /* ignore */ }
  } }, 'Copy');
}

function findingCard(f, s) {
  const st = findingStatus(f, s);
  const ev = h('details', { class: 'an-ev', open: openEv.has(f.id) ? true : null, ontoggle: (e) => { if (e.target.open) openEv.add(f.id); else openEv.delete(f.id); } }, h('summary', null, `View evidence (${(f.evidence || []).length})`),
    h('ul', null, (f.evidence || []).map((e) => h('li', null, e))));
  return h('div', { class: `an-find sev-${f.severity}` },
    h('div', { class: 'an-find-head' },
      h('span', { class: `chip sev ${f.severity === 'cleared' ? 'sev-cleared' : `sev-${f.severity}`}` }, SEVL[f.severity] || f.severity),
      h('b', null, f.title), statusChip(st)),
    f.cause ? h('p', { class: 'an-cause' }, h('span', { class: 'muted' }, 'Likely cause: '), f.cause) : null,
    (f.evidence || []).length ? ev : null);
}

function runbookCard(r) {
  return h('div', { class: 'an-rb' },
    h('div', { class: 'an-find-head' }, h('span', { class: 'chip an-tag' }, 'Runbook'), h('b', null, r.title),
      r.needsAdmin ? h('span', { class: 'chip chip-admin' }, 'Needs admin') : null,
      r.risk ? h('span', { class: `chip an-risk risk-${r.risk}` }, `${r.risk} risk`) : null),
    r.finding ? h('small', { class: 'muted' }, `For: ${r.finding}`) : null,
    h('ol', { class: 'an-steps' }, (r.steps || []).map((st) => h('li', null, st.text,
      st.command ? h('div', { class: 'an-cmd' }, h('code', null, st.command), copyBtn(st.command)) : null))),
    r.verify ? h('p', { class: 'an-verify' }, h('span', { class: 'muted' }, 'Verify: '), r.verify) : null,
    r.needsAdmin ? h('p', null, h('small', { class: 'muted' }, 'SystemDash never runs anything as admin. Run these steps yourself, then press Refresh to check again.')) : null);
}

function sessionCard(s) {
  const working = s.status === 'working';
  const steps = working ? (AN.A.live.get(s.id) || (s.steps || []).map((x) => x.text)) : [];
  const tokens = s.usage ? (Number(s.usage.input || 0) + Number(s.usage.output || 0)) : 0;
  return h('section', { class: `card pad an-session ${working ? 'working' : ''}` },
    h('div', { class: 'an-s-head' },
      h('span', { class: 'chip an-tag' }, KIND[s.kind] || 'Question'),
      h('b', { class: 'an-q' }, s.kind === 'review' ? 'Health review' : s.question),
      h('small', { class: 'muted an-meta' }, `${s.started ? ago(Date.parse(s.started)) : ''}${tokens ? ` · ${tokens.toLocaleString()} tokens` : ''}${s.model ? ` · ${s.model}` : ''}`)),
    working ? h('div', { class: 'an-working' }, h('div', { class: 'an-spin', 'aria-hidden': 'true' }), h('ul', { class: 'an-trail' }, steps.slice(-8).map((t) => h('li', null, t))),
      h('button', { class: 'btn', type: 'button', onclick: () => AN.cancel() }, 'Stop')) : null,
    s.status === 'failed' ? h('div', { class: 'card warn pad' }, h('b', null, 'Analyst could not finish. '), s.error) : null,
    s.status === 'stopped' ? h('p', { class: 'muted' }, 'Stopped.') : null,
    s.answer ? h('p', { class: 'an-answer' }, s.answer) : null,
    (s.findings || []).length ? h('div', { class: 'an-group' }, h('h3', { class: 'sub' }, 'Findings'), (s.findings || []).map((f) => findingCard(f, s))) : null,
    (s.plans || []).length ? h('div', { class: 'an-group' }, h('h3', { class: 'sub' }, 'Proposed remediations'), (s.plans || []).map((id) => planCard(id))) : null,
    (s.runbooks || []).length ? h('div', { class: 'an-group' }, h('h3', { class: 'sub' }, 'Runbooks'), (s.runbooks || []).map(runbookCard)) : null);
}

function setupCard() {
  const st = AN.A.st;
  const why = !st.loaded ? (st.disabled ? 'Analyst is disabled with the kill switch. SystemDash works as a plain dashboard.' : 'Analyst is not part of this version.')
    : st.killed ? 'Analyst was disabled. Restart SystemDash to finish turning it off.'
      : !st.on ? 'Analyst is off. It is an optional AI agent that reads what SystemDash shows, works out causes, and proposes fixes you approve.'
        : 'Add your Anthropic API key to start.';
  return h('div', { class: 'empty' }, h('h3', null, 'Analyst'), h('p', null, why),
    h('button', { class: 'btn primary', type: 'button', onclick: () => openSettings('analyst') }, st.loaded && !st.killed ? 'Set up Analyst' : 'Settings'));
}

function askBox() {
  if (askEl) { askEl.querySelector('.btn').disabled = !!AN.A.st.busy; return askEl; }
  const input = h('input', { type: 'text', class: 'an-input', placeholder: 'Why did my PC restart last night?', maxlength: 2000, 'aria-label': 'Ask Analyst' });
  const go = () => { const q = input.value.trim(); if (!q) { input.focus(); return; } AN.ask(q).then(() => { input.value = ''; }).catch((e) => alert(e.message)); };
  input.addEventListener('keydown', (e) => { if (e.key === 'Enter') go(); });
  askEl = h('div', { class: 'an-ask' }, input, h('button', { class: 'btn primary', type: 'button', disabled: AN.A.st.busy ? true : null, onclick: go }, 'Ask Analyst'));
  return askEl;
}

const put = (el, ...kids) => el.replaceChildren(...kids.flat(Infinity).filter((k) => k != null && k !== false));

function draw(el) {
  const st = AN.A.st;
  const head = h('div', { class: 'an-head' },
    h('h2', null, 'Analyst ', h('span', { class: `chip an-state state-${AN.statusText().toLowerCase().replace(/\s+/g, '-')}` }, AN.statusText())),
    h('div', { class: 'an-head-btns' },
      AN.ready() ? h('button', { class: 'btn primary', type: 'button', disabled: st.busy ? true : null, title: 'Read everything SystemDash shows and report what matters', onclick: () => AN.review().catch((e) => alert(e.message)) }, 'Health review') : null,
      h('button', { class: 'btn', type: 'button', onclick: () => openSettings('analyst') }, 'Analyst settings')));
  if (!AN.ready()) { put(el, head, setupCard(), recordsPanel(), draftsPanel()); return; }
  const list = AN.A.sessions;
  put(el, head, askBox(),
    h('p', { class: 'an-note' }, h('small', { class: 'muted' }, 'Analyst reads this PC and proposes. Nothing changes until you press Remediate on a plan. What it sends to Anthropic has names, addresses and serial numbers removed.')),
    !AN.A.sessionsLoaded ? h('p', { class: 'muted' }, 'Loading...') : list.length ? list.map(sessionCard)
      : h('div', { class: 'empty' }, h('h3', null, 'Nothing yet'), h('p', null, 'Run a Health review, ask a question, or press Diagnose on any issue.')),
    recordsPanel(), draftsPanel());
}

export function mount(ctx) {
  ctx.el.classList.add('an-page');
  askEl = null;
  draw(ctx.el);
  AN.refreshStatus().then(() => Promise.all([AN.loadSessions(), loadRemediation()])).catch(() => {}).finally(() => draw(ctx.el));
  return () => ctx.el.classList.remove('an-page');
}
export function update(topics, ctx) {
  if (topics.has('analyst') || topics.has('remediation')) draw(ctx.el);
}
