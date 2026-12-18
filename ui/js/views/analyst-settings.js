// Settings > Analyst: turn the AI agent on (warning first), the API key, the model, the opt-in automatic health review.
import { h } from '../util.js';
import * as AN from '../analyst.js';

const fail = (e) => alert(e.message);

const WARN = 'Analyst sends information about this PC to Anthropic (an AI company) so its model can read it: the issues SystemDash shows, check results and event log entries it asks for. Names, addresses, serial numbers and keys are removed first. It is billed to your own API key. It never changes the PC on its own: fixes run only when you press Remediate, and each one can be rolled back.';

export function analystTab(repaint, extra = () => []) {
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
