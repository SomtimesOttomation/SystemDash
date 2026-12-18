// Remediation: plans the Analyst proposes (Remediate after you confirm), remediation records (evidence before and
// after, the checks re-run, Verify again, Roll back) and the playbook library (draft playbooks to review and approve).
// None of this is AI: the backend runs fixed, reviewed scripts as the normal user.
import { h, ago } from './util.js';
import * as bridge from './bridge.js';
import { notify } from './store.js';
import { overlay } from './views/settings.js';

export const R = { plans: new Map(), records: [], drafts: [], playbooks: [], busy: false, available: false, loaded: false, last: null };

const REC = { applying: ['Remediating...', 'st-pending'], remediated: ['Remediated', 'st-done'], verified: ['Verified', 'st-verified'], recurred: ['Recurred', 'st-bad'],
  'did-not-stick': ['Did not stick', 'st-bad'], 'not-needed': ['Already resolved', 'st-done'], failed: ['Failed', 'st-bad'], 'rolled-back': ['Rolled back', 'st-dismissed'], 'rollback-failed': ['Rollback failed', 'st-bad'] };
const PLAN = { pending: ['Remediation pending', 'st-pending'], approved: ['Remediating...', 'st-pending'], applied: ['Applied', 'st-done'], dismissed: ['Dismissed', 'st-dismissed'], failed: ['Failed', 'st-bad'], 'not-needed': ['Already resolved', 'st-done'] };
const chip = (map, key) => { const [t, c] = map[key] || [key, '']; return h('span', { class: `chip an-st ${c}` }, t); };
const list = (x) => (Array.isArray(x) ? x : x ? [x] : []);
const fail = (e) => alert(e.message);
export const canRollBack = (r) => r.undo && ['remediated', 'verified', 'recurred', 'did-not-stick', 'rollback-failed'].includes(r.status);

function upsertRecord(r) { const i = R.records.findIndex((x) => x.id === r.id); if (i >= 0) R.records[i] = r; else R.records.unshift(r); R.records.sort((a, b) => String(b.id).localeCompare(String(a.id))); }
function onEvent(d) {
  if (!d) return;
  if (d.type === 'plan' && d.plan) R.plans.set(d.plan.id, d.plan);
  else if (d.type === 'record' && d.record) { upsertRecord(d.record); R.busy = d.record.status === 'applying'; }
  else if (d.type === 'draft' && d.draft) { R.drafts = [d.draft, ...R.drafts.filter((x) => x.id !== d.draft.id)]; }
  else if (d.type === 'rollbackAll') { R.busy = false; R.last = `Roll back all: ${d.ok} undone${d.failed ? `, ${d.failed} could not be undone (see the records)` : ''}.`; }
  else if (d.type === 'error') { R.busy = false; R.last = d.text; }
  notify('remediation');
  if (d.type !== 'plan') setTimeout(() => loadRemediation().catch(() => {}), 600);
}
bridge.on('remediation', onEvent);

export async function loadRemediation() {
  const r = await bridge.request('remediation.list');
  R.available = !!r.available; R.busy = !!r.busy; R.loaded = true;
  R.plans = new Map(list(r.plans).map((p) => [p.id, p]));
  R.records = list(r.records); R.drafts = list(r.drafts); R.playbooks = list(r.playbooks);
  notify('remediation');
  return R;
}
const recordOf = (planId) => R.records.find((r) => r.plan === planId);

// ---- a proposed remediation ----------------------------------------------------------------------------------
function confirmApply(p) {
  overlay((close) => h('div', null,
    h('h2', null, 'Remediate?'),
    h('p', null, h('b', null, p.playbookTitle), ' ', h('span', { class: `chip an-risk risk-${p.risk}` }, `${p.risk} risk`)),
    h('p', null, p.why),
    h('ol', { class: 'an-steps' }, list(p.steps).map((s) => h('li', null, s))),
    Object.keys(p.params || {}).length ? h('p', null, h('small', { class: 'muted' }, 'With: '), Object.entries(p.params).map(([k, v]) => h('code', { class: 'an-param' }, `${k} = ${v}`))) : null,
    h('p', null, h('small', null, p.undo ? 'Runs as you (no admin). Everything it changes is recorded so you can roll it back.' : 'Runs as you (no admin). It changes no settings, so there is nothing to roll back.')),
    h('p', { style: { textAlign: 'right', display: 'flex', gap: '8px', justifyContent: 'flex-end' } },
      h('button', { class: 'btn', type: 'button', onclick: close }, 'Cancel'),
      h('button', { class: 'btn primary', type: 'button', onclick: () => { close(); R.busy = true; notify('remediation'); bridge.request('remediation.apply', { planId: p.id, confirmed: true }).then(() => loadRemediation(), (e) => { R.busy = false; notify('remediation'); fail(e); }); } }, 'Remediate'))));
}

export function planCard(id) {
  const p = R.plans.get(id);
  if (!p) return h('div', { class: 'an-plan muted' }, R.loaded ? 'This plan is no longer available.' : 'Loading...');
  const rec = recordOf(p.id);
  const pending = p.status === 'pending' || (p.status === 'failed' && !rec);
  return h('div', { class: 'an-plan' },
    h('div', { class: 'an-find-head' }, h('span', { class: 'chip an-tag' }, 'Playbook'), h('b', null, p.playbookTitle),
      h('span', { class: `chip an-risk risk-${p.risk}` }, `${p.risk} risk`), p.undo ? h('span', { class: 'chip' }, 'Can be rolled back') : null,
      rec ? chip(REC, rec.status) : chip(PLAN, p.status)),
    p.finding ? h('small', { class: 'muted' }, `Fixes: ${p.finding}`) : null,
    h('p', { class: 'an-cause' }, p.why),
    p.expected ? h('p', { class: 'an-verify' }, h('span', { class: 'muted' }, 'Proof it worked: '), p.expected) : null,
    pending ? h('div', { class: 'an-btns' },
      h('button', { class: 'btn primary', type: 'button', disabled: R.busy ? true : null, onclick: () => confirmApply(p) }, 'Remediate'),
      h('button', { class: 'btn', type: 'button', onclick: () => bridge.request('remediation.dismiss', { planId: p.id }).then(() => loadRemediation(), fail) }, 'Dismiss')) : null,
    rec ? recordBody(rec, { compact: true }) : null);
}

export function findingStatus(f, s) {
  if (f.status === 'dismissed' || f.severity === 'cleared') return 'dismissed';
  const plans = list(s?.plans).map((id) => R.plans.get(id)).filter((p) => p && p.finding === f.title);
  for (const p of plans) {
    const rec = recordOf(p.id);
    if (rec) {
      if (rec.status === 'verified' || rec.status === 'not-needed') return 'verified';
      if (rec.status === 'remediated') return 'remediated';
      if (rec.status === 'recurred' || rec.status === 'did-not-stick') return 'recurred';
      if (rec.status === 'applying') return 'pending';
    } else if (p.status === 'pending' || p.status === 'approved') return 'pending';
    else if (p.status === 'dismissed') return 'dismissed';
  }
  return 'open';
}

// ---- remediation records: the evidence, and Verify again / Roll back -------------------------------------------
const openEv = new Set();
const fmt = (t) => (t ? new Date(t).toLocaleString() : '');
function recordBody(r, { compact = false } = {}) {
  const key = `${compact ? 'p' : 'r'}:${r.id}`;
  const ev = h('details', { class: 'an-ev', open: openEv.has(key) ? true : null, ontoggle: (e) => { if (e.target.open) openEv.add(key); else openEv.delete(key); } }, h('summary', null, 'View evidence'),
    h('dl', { class: 'kv an-proof' },
      h('dt', null, 'Before'), h('dd', null, r.before ? `${r.before.evidence} (${fmt(r.before.at)})` : '\u2014'),
      h('dt', null, 'Change'), h('dd', null, r.changed || '\u2014'),
      h('dt', null, 'After'), h('dd', null, r.after ? `${r.after.evidence} (${fmt(r.after.at)})` : '\u2014'),
      list(r.checks).length ? [h('dt', null, 'Checks re-run'), h('dd', null, list(r.checks).map((c) => h('div', null, `${c.id}: ${c.before?.critical || 0} critical, ${c.before?.warning || 0} warnings \u2192 ${c.after?.critical || 0} critical, ${c.after?.warning || 0} warnings`)))] : null,
      list(r.verifications).length ? [h('dt', null, 'Verifications'), h('dd', null, list(r.verifications).map((v) => h('div', null, `${fmt(v.at)}: ${v.present ? 'problem back' : 'still fixed'} \u2014 ${v.evidence}`)))] : null,
      r.rollback ? [h('dt', null, 'Rollback'), h('dd', null, r.rollback.error ? `Failed: ${r.rollback.error}` : `${fmt(r.rollback.at)}: ${r.rollback.restored}`)] : null,
      h('dt', null, 'Playbook'), h('dd', null, h('code', null, `${r.playbook} \u00b7 sha256 ${String(r.playbookHash || '').slice(0, 12)}`)),
      h('dt', null, 'Record'), h('dd', null, h('code', null, r.id))),
    list(r.log).length ? h('ol', { class: 'an-log' }, list(r.log).map((l) => h('li', null, h('small', { class: 'muted' }, new Date(l.at).toLocaleTimeString()), ' ', l.text))) : null);
  const watching = r.status === 'remediated' && r.watchUntil ? `Watching until ${fmt(r.watchUntil)}; then Verify again marks it Verified.` : '';
  return h('div', { class: 'an-recbody' },
    r.error ? h('p', { class: 'an-err' }, r.error) : null,
    watching ? h('p', null, h('small', { class: 'muted' }, watching)) : null,
    ev,
    h('div', { class: 'an-btns' },
      ['remediated', 'verified', 'recurred', 'did-not-stick'].includes(r.status) ? h('button', { class: 'btn', type: 'button', onclick: () => bridge.request('remediation.verify', { recordId: r.id }).then(() => { R.last = 'Verifying...'; notify('remediation'); }, fail) }, 'Verify again') : null,
      canRollBack(r) ? h('button', { class: 'btn', type: 'button', disabled: R.busy ? true : null, onclick: () => { if (confirm(`Roll back "${r.playbookTitle}"? ${r.changed ? `This undoes: ${r.changed}` : ''}`)) bridge.request('remediation.rollback', { recordId: r.id, confirmed: true }).then(() => { R.busy = true; notify('remediation'); }, fail); } }, 'Roll back') : null,
      compact ? null : null));
}

export function recordsPanel() {
  if (!R.available || !R.records.length) return R.last ? h('p', { class: 'muted' }, R.last) : null;
  return h('section', { class: 'card pad an-session' },
    h('div', { class: 'an-s-head' }, h('h3', { class: 'sub', style: { margin: 0, flex: 1 } }, 'Remediation records'), h('small', { class: 'muted' }, 'Every change, its evidence, and how to undo it')),
    R.last ? h('p', { class: 'muted' }, R.last) : null,
    R.records.map((r) => h('div', { class: 'an-rec' },
      h('div', { class: 'an-find-head' }, h('b', null, r.playbookTitle || r.playbook), chip(REC, r.status), h('small', { class: 'muted' }, r.applied ? ago(Date.parse(r.applied)) : r.started ? ago(Date.parse(r.started)) : '')),
      r.finding ? h('small', { class: 'muted' }, `For: ${r.finding}`) : null,
      recordBody(r))));
}

// ---- the playbook library and drafts to review -----------------------------------------------------------------
function codeBlock(title, text) { return [h('div', { class: 'an-code-t' }, title), h('pre', { class: 'an-code' }, text || '')]; }
function draftCard(d) {
  const lint = d.lint || {};
  const blocked = list(lint.blocked), warns = list(lint.warnings);
  const ack = h('input', { type: 'checkbox' });
  return h('div', { class: 'an-draft' },
    h('div', { class: 'an-find-head' }, h('span', { class: 'chip an-tag' }, 'Draft playbook'), h('b', null, d.title), h('span', { class: `chip an-risk risk-${d.risk}` }, `${d.risk} risk`)),
    h('p', { class: 'an-cause' }, d.description),
    d.reason ? h('small', { class: 'muted' }, `Suggested because: ${d.reason}`) : null,
    blocked.length ? h('div', { class: 'card warn pad' }, h('b', null, 'Cannot be approved: '), blocked.join('; ')) : null,
    warns.length ? h('p', null, h('small', null, h('b', null, 'Look closely: '), warns.join('; '))) : null,
    h('details', { class: 'an-ev', open: openEv.has(`d:${d.id}`) ? true : null, ontoggle: (e) => { if (e.target.open) openEv.add(`d:${d.id}`); else openEv.delete(`d:${d.id}`); } }, h('summary', null, 'Review scripts'), codeBlock('Test (is the problem there?)', d.test), codeBlock('Apply (the change)', d.apply), codeBlock('Roll back (the undo)', d.rollback)),
    h('div', { class: 'an-btns' },
      blocked.length ? null : h('label', null, ack, ' I reviewed the scripts'),
      blocked.length ? null : h('button', { class: 'btn primary', type: 'button', onclick: () => { if (!ack.checked) { alert('Review the scripts and tick the box first.'); return; } bridge.request('playbook.approve', { id: d.id, confirmed: true }).then(() => loadRemediation(), fail); } }, 'Approve to library'),
      h('button', { class: 'btn', type: 'button', onclick: () => bridge.request('playbook.reject', { id: d.id }).then(() => loadRemediation(), fail) }, 'Reject')));
}
export function draftsPanel() {
  if (!R.available || (!R.drafts.length && !R.playbooks.length)) return null;
  return h('section', { class: 'card pad an-session' },
    h('div', { class: 'an-s-head' }, h('h3', { class: 'sub', style: { margin: 0, flex: 1 } }, 'Playbooks'), h('small', { class: 'muted' }, 'What Remediate can run: fixed scripts, as you, each with a rollback')),
    R.drafts.map(draftCard),
    h('details', { class: 'an-ev' }, h('summary', null, `Library (${R.playbooks.length})`),
      h('ul', { class: 'an-lib' }, R.playbooks.map((p) => h('li', null,
        h('b', null, p.title), ' ', h('span', { class: 'chip' }, p.source === 'built-in' ? 'Built-in' : 'Approved by you'),
        p.ok ? null : h('span', { class: 'chip an-st st-bad' }, 'Changed since approval: disabled'),
        h('br'), h('small', { class: 'muted' }, p.description),
        p.source === 'approved' ? h('button', { class: 'btn an-copy', type: 'button', onclick: () => { if (confirm(`Remove "${p.title}" from the library?`)) bridge.request('playbook.remove', { id: p.id }).then(() => loadRemediation(), fail); } }, 'Remove') : null)))));
}
