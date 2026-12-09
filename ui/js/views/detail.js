// A detail page: live counters (where the page has them), then for each of its checks the issues, what could not be
// read without admin, and the result sections (key/value lists and sortable tables).
import * as S from '../store.js';
import { h, ago } from '../util.js';
import { sectionHead, emptyState, issueList, unavailableList, renderSections, livePanel, failNote } from '../components.js';

export function liveFor(ctx) { return !!S.page(ctx.arg)?.live; }
export function mount(ctx) {
  const p = S.page(ctx.arg);
  if (p) S.loadChecks(p.checks);
  draw(ctx);
}
export function update(topics, ctx) {
  if (['checks', 'sync', 'settings', 'traffic'].some((t) => topics.has(t))) draw(ctx);
  else if (topics.has('livedata')) { const lp = ctx.el.querySelector('.live-panel'); if (lp) lp.replaceWith(livePanel(ctx.arg)); }
}

function draw(ctx) {
  const { el } = ctx;
  const p = S.page(ctx.arg);
  if (!p) { el.replaceChildren(emptyState('No such page', 'Go back to the overview.', h('a', { class: 'btn', href: '#/' }, 'Overview'))); return; }
  const at = S.checkedAt(p.checks);
  const ms = p.checks.map((id) => S.result(id)?.ms || 0).reduce((a, b) => a + b, 0);
  const running = S.state.sync.running;
  const mine = running && (!S.state.sync.ids || p.checks.some((id) => S.state.sync.ids.includes(id)));
  const btn = h('button', {
    class: 'btn', type: 'button', disabled: running || S.state.halted ? true : null,
    title: S.state.halted ? 'Paused: resume first' : `Runs ${p.checks.length === 1 ? 'this check' : 'these checks'} again (F5)`,
    onclick: () => S.runChecks(p.checks).catch((e) => alert(e.message)),
  }, mine ? 'Checking...' : p.online ? 'Check for updates' : 'Re-check');
  const out = [sectionHead(p.title, at ? `checked ${ago(at)}${ms ? ` · took ${(ms / 1000).toFixed(1)} s` : ''}` : 'not checked yet', btn)];
  if (p.online) out.push(h('p', { class: 'online-note' }, h('small', null, 'This page goes online only when you press Check for updates: WinGet asks Microsoft\u2019s app catalog which of your apps have newer versions, and SystemDash downloads CISA\u2019s list of actively exploited vulnerabilities (at most once a day). Run diagnostics never does. Nothing is installed.')));
  if (p.live) out.push(h('section', { class: 'card pad' }, h('h3', { class: 'sub' }, 'Live'), livePanel(p.id)));
  for (const id of p.checks) {
    const r = S.result(id);
    const err = S.keyError(`check:${id}`);
    if (p.checks.length > 1) out.push(h('h2', { class: 'check-title' }, S.checkTitle(id)));
    if (err) out.push(failNote(err));
    if (!r) {
      if (!err) out.push(emptyState(mine ? 'Checking...' : 'Not checked yet', mine ? null : 'Press Re-check, or Run diagnostics on the overview.'));
      continue;
    }
    const issues = (r.issues || []).map((i) => ({ ...i, check: id }));
    if (issues.length) out.push(h('section', { class: 'card pad' }, issueList(issues)));
    const un = unavailableList(r.unavailable || []);
    if (un) out.push(un);
    out.push(...renderSections(r));
  }
  el.replaceChildren(...out);
}
