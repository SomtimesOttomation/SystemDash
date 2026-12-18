// Settings > Analyst: turn the AI agent on (warning first), the API key, the model, the opt-in automatic health review.
import { h } from '../util.js';
import * as AN from '../analyst.js';
import { R, loadRemediation, canRollBack } from '../remediation.js';
import * as bridge from '../bridge.js';
import { subscribe } from '../store.js';

const fail = (e) => alert(e.message);

const WARN = 'Analyst sends information about this PC to Anthropic (an AI company) so its model can read it: the issues SystemDash shows, check results and event log entries it asks for. Names, addresses, serial numbers and keys are removed first. It is billed to your own API key. It never changes the PC on its own: fixes run only when you press Remediate, and each one can be rolled back.';

// The kill switch and Roll back all: always shown, whatever the Analyst's state (they work without the AI code).
function safetyPanel(repaint) {
  const st = AN.A.st;
  const box = h('div', { class: 'an-safety' });
  const paint = () => {
    const undoable = R.records.filter(canRollBack);
    box.replaceChildren(
      h('hr', { style: { border: 0, borderTop: '1px solid var(--line)' } }),
      h('p', null, h('b', null, 'Kill switch')),
      AN.loaded()
        ? h('p', null, h('button', { class: 'btn danger', type: 'button', onclick: () => {
          if (!confirm('Disable Analyst?\n\nIt stops at once, sends nothing more to Anthropic, and its AI code is not loaded again (even after a restart) until you re-enable it here.\n\nChanges it already made stay until you roll them back below.')) return;
          AN.kill().then(repaint, fail);
        } }, 'Disable Analyst'), ' ', h('small', { class: 'muted' }, 'Instant. Also: tools\\Disable-SystemDashAnalyst.bat, if SystemDash will not open.'))
        : h('p', null, st.disabled || st.killed
          ? [h('span', { class: 'chip an-state state-disabled' }, 'Disabled'), ' ', h('button', { class: 'btn', type: 'button', onclick: () => AN.reenable().then((s) => { if (s.restart) alert('Analyst can load again. Restart SystemDash (or Restart & Reload in DashLauncher), then turn it on here.'); repaint(); }, fail) }, 'Re-enable')]
          : h('small', { class: 'muted' }, 'Analyst is not part of this version.')),
      h('p', null, h('b', null, 'Roll back all remediations ')),
      !R.loaded ? h('p', { class: 'muted' }, 'Loading...')
        : undoable.length
          ? h('div', null,
            h('ul', { class: 'an-undo' }, undoable.map((r) => h('li', null, `${r.playbookTitle}: ${r.changed || ''}`))),
            h('button', { class: 'btn', type: 'button', disabled: R.busy ? true : null, onclick: () => {
              if (!confirm(`Undo all ${undoable.length} change(s) the Analyst's remediations made, newest first?`)) return;
              bridge.request('remediation.rollbackAll', { confirmed: true }).then(() => { R.busy = true; R.last = 'Rolling back...'; paint(); }, fail);
            } }, `Roll back all (${undoable.length})`))
          : h('p', null, h('small', { class: 'muted' }, R.records.length ? 'Nothing left to roll back.' : 'No remediations have been run.')),
      R.last ? h('p', null, h('small', null, R.last)) : null,
      h('p', null, h('small', { class: 'muted' }, 'Last resort: install SystemDash v0.4.0 (the version before Analyst) from its drop-in zip. Roll back first: removing the code does not undo changes already made.')));
  };
  loadRemediation().then(paint, () => { R.loaded = true; paint(); });
  const off = subscribe((t) => { if (!box.isConnected) { off(); return; } if (t.has('remediation')) paint(); });
  paint();
  return box;
}

export function analystTab(repaint, extra = () => [safetyPanel(repaint)]) {
  const st = AN.A.st;
  if (!st.loaded || st.killed) {
    return [
      h('p', null, h('b', null, 'Analyst '), h('span', { class: 'chip' }, st.disabled || st.killed ? 'Disabled' : 'Not available')),
      h('p', null, h('small', null, st.disabled || st.killed ? 'The kill switch is on: the AI code is not loaded and nothing is sent anywhere. SystemDash works as a plain dashboard.' : 'This version of SystemDash has no Analyst.')),
      ...extra(),
    ];
  }
  const out = [];
  if (!st.on) {
    const ack = h('input', { type: 'checkbox' });
    out.push(h('p', null, h('b', null, 'Analyst is off')),
      h('p', { class: 'card warn pad' }, WARN),
      h('p', null, h('label', null, ack, ' I understand. Data about this PC will be sent to Anthropic when I use Analyst.')),
      h('p', null, h('button', { class: 'btn primary', type: 'button', onclick: () => { if (!ack.checked) { alert('Tick the box first.'); return; } AN.enable(true).then(repaint, fail); } }, 'Turn on Analyst')));
  } else {
    out.push(h('p', null, h('b', null, 'Analyst is on '), h('button', { class: 'btn', type: 'button', style: { marginLeft: '8px' }, onclick: () => AN.turnOff().then(repaint, fail) }, 'Turn off')),
      h('p', null, h('small', null, 'Turning it off stops any request in progress. Your key and history stay until you remove them.')));
  }
  // the key: sent to the backend once, kept with Windows DPAPI; the page only ever sees its last four characters
  const key = h('input', { type: 'password', class: 'an-key', placeholder: 'sk-ant-...', autocomplete: 'off', spellcheck: 'false', 'aria-label': 'Anthropic API key' });
  out.push(h('hr', { style: { border: 0, borderTop: '1px solid var(--line)' } }),
    h('p', null, h('b', null, 'Anthropic API key ')),
    st.hasKey
      ? h('p', null, h('span', { class: 'chip' }, `Saved: ${st.keyHint || 'yes'}`), ' ', h('button', { class: 'btn', type: 'button', onclick: () => { if (confirm('Remove the saved key from this PC?')) AN.clearKey().then(repaint, fail); } }, 'Remove key'))
      : null,
    h('p', null, key, ' ', h('button', { class: 'btn', type: 'button', onclick: () => { const v = key.value.trim(); key.value = ''; if (!v) return; AN.setKey(v).then(repaint, fail); } }, st.hasKey ? 'Replace key' : 'Save key')),
    h('p', null, h('small', null, 'Create one at console.anthropic.com. It is stored encrypted for your Windows account on this PC only (%LOCALAPPDATA%\\SystemDash\\analyst), never in reports, logs or the repo. Usage is billed by Anthropic.')));
  const sel = h('select', { 'aria-label': 'Model', onchange: (e) => AN.setModel(e.target.value).then(repaint, fail) },
    [...new Set([...(st.models || []), st.model].filter(Boolean))].map((m) => h('option', { value: m, selected: m === st.model ? true : null }, m)));
  out.push(h('p', null, h('b', null, 'Model '), sel), h('p', null, h('small', null, 'Sonnet is the balance of quality and cost. Opus is the most thorough; Haiku the cheapest.')));
  // automatic health review after each diagnostics run: opt-in, with its own warning
  if (!st.review) {
    const ack2 = h('input', { type: 'checkbox' });
    out.push(h('hr', { style: { border: 0, borderTop: '1px solid var(--line)' } }),
      h('p', null, h('b', null, 'Health review after each run: '), 'off (you start reviews yourself)'),
      h('p', null, h('label', null, ack2, ' Review automatically after every diagnostics run (each one is an API request billed to your key, and sends data about the PC).')),
      h('p', null, h('button', { class: 'btn', type: 'button', onclick: () => { if (!ack2.checked) { alert('Tick the box first.'); return; } AN.setAutoReview(true, true).then(repaint, fail); } }, 'Turn on automatic reviews')));
  } else {
    out.push(h('hr', { style: { border: 0, borderTop: '1px solid var(--line)' } }),
      h('p', null, h('b', null, 'Health review after each run: '), 'on ', h('button', { class: 'btn', type: 'button', onclick: () => AN.setAutoReview(false, false).then(repaint, fail) }, 'Switch back to manual')));
  }
  out.push(...extra());
  return out;
}
