// Overview: the health summary first (issues by severity, each linking to its page), then one card per page.
import * as S from '../store.js';
import { seatMap } from '../seatmap.js';
import { h, ago } from '../util.js';
import { sectionHead, emptyState, issueList, sevCounts, pageCard, liveLine, withCalc } from '../components.js';
import { openReport } from './report.js';

export const live = true;
export function mount(ctx) { draw(ctx); S.loadAll(); }
export function update(topics, ctx) {
  if (['checks', 'sync', 'settings', 'traffic'].some((t) => topics.has(t))) draw(ctx);
  else if (topics.has('livedata')) {
    // only the live lines change, so open details and focus stay put
    ctx.el.querySelectorAll('.pcard[data-page]').forEach((c) => {
      const p = S.page(c.dataset.page); if (!p?.live) return;
      const old = c.querySelector('.card-live'); const now = liveLine(p.id);
      if (old && now) old.replaceWith(now); else if (now) c.querySelector('.pcard-foot').before(now); else if (old) old.remove();
    });
  }
}

function runButton() {
  const sy = S.state.sync;
  return h('button', {
    class: 'btn primary', type: 'button', disabled: sy.running || S.state.halted ? true : null,
    title: S.state.halted ? 'Paused: resume first' : 'Runs every check. Reads only; changes nothing.',
    onclick: () => S.runAll().catch((e) => alert(e.message)),
  }, sy.running ? `Running... ${sy.pct || 0}%` : 'Run diagnostics');
}

function health() {
  const n = S.issueCounts();
  const at = S.checkedAt();
  const issues = S.allIssues();
  const shown = issues.filter((i) => i.sev !== 'info');
  const info = issues.filter((i) => i.sev === 'info');
  const badge = n.critical + n.warning;
  return h('section', { class: `card pad health ${n.critical ? 'has-critical' : n.warning ? 'has-warning' : 'all-good'}` },
    h('div', { class: 'health-seats' }, seatMap({ width: 340 })),
    h('div', { class: 'health-main' },
      h('div', { class: 'health-top' },
        h('div', { class: 'health-score' },
          h('b', withCalc('badge', 'health-num'), String(badge)),
          h('span', null, badge === 1 ? 'issue to look at' : 'issues to look at')),
        h('div', { class: 'health-meta' }, sevCounts(n, { showZero: true }),
          h('small', null, at ? `Checked ${ago(at)} \u00b7 ${S.state.results.size} of ${S.state.checksList.length} checks` : ''))),
      shown.length ? issueList(shown, { link: true }) : h('p', { class: 'health-ok' }, n.info ? 'Nothing critical and no warnings.' : 'No problems found.'),
      info.length ? h('details', { class: 'health-info' }, h('summary', null, `${info.length} info item${info.length === 1 ? '' : 's'}`), issueList(info, { link: true })) : null));
}

function draw({ el }) {
  const right = h('div', { class: 'head-actions' }, S.anyResults() ? h('button', { class: 'btn', type: 'button', onclick: openReport }, 'Export report') : null, runButton());
  const out = [sectionHead('Health', S.state.sync.running ? S.state.sync.text : '', right)];
  if (!S.anyResults()) {
    out.push(emptyState('No diagnostics yet',
      S.state.sync.running ? 'Running the checks now. Results appear as each one finishes.'
        : 'Run diagnostics to check this PC: hardware, Windows, updates, startup, stability and recent errors. It takes about 10 to 40 seconds, reads only, and changes nothing.',
      S.state.sync.running ? null : runButton()));
  } else out.push(health());
  out.push(sectionHead('This PC', ''));
  out.push(h('div', { class: 'grid pgrid' }, S.PAGES.filter((p) => p.id !== 'battery' || S.result('battery')?.extra?.present !== false).map(pageCard)));
  el.replaceChildren(...out);
}
