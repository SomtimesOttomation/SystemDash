// Verify exposure: is the installed version really inside the versions NVD lists as affected by a CVE? Not AI: one
// NVD request per CVE, only when the person presses the button (or the Analyst asks with its verify_cve tool).
import { h } from './util.js';
import * as bridge from './bridge.js';
import { notify } from './store.js';

const V = new Map();          // `${cve}|${product}|${version}` -> verdict { verdict, label, reason, evidence, fixedIn, url, at }
const busy = new Set();
const key = (i) => `${i.cve}|${i.product}|${i.version}`;
const LABEL = { confirmed: 'Confirmed exposure', 'not-exposed': 'Not exposed (patched)', inconclusive: 'Inconclusive', error: 'Could not verify' };

bridge.on('cve', (d) => { if (!d) return; const k = key(d); busy.delete(k); V.set(k, d); notify('checks', 'cve'); });
export async function loadVerdicts() {
  try { const all = await bridge.request('cve.list'); Object.entries(all || {}).forEach(([k, v]) => V.set(k, v)); notify('checks', 'cve'); } catch (e) { /* not part of this version */ }
}

export function cveVerify(i) {
  if (!i.cve) return null;
  const k = key(i), v = V.get(k);
  const btn = h('button', { class: 'issue-ai', type: 'button', disabled: busy.has(k) ? true : null, title: 'Compare the installed version with the versions NVD lists as affected (one request to nvd.nist.gov)',
    onclick: (e) => { e.stopPropagation(); busy.add(k); notify('checks'); bridge.request('cve.verify', { cve: i.cve, product: i.product, version: i.version }).catch((err) => { busy.delete(k); notify('checks'); alert(err.message); }); } },
  busy.has(k) ? 'Verifying...' : v ? 'Verify again' : 'Verify exposure');
  if (!v) return btn;
  return h('span', { class: 'cve-v' },
    h('span', { class: `chip cve-chip cve-${v.verdict}`, title: v.reason || '' }, v.label || LABEL[v.verdict] || v.verdict),
    h('details', { class: 'an-ev cve-ev', onclick: (e) => e.stopPropagation() }, h('summary', null, 'View evidence'),
      h('p', null, v.reason), h('ul', null, (v.evidence || []).map((x) => h('li', null, x))),
      v.at ? h('small', { class: 'muted' }, `Checked ${new Date(v.at).toLocaleString()} against ${v.source || 'NVD'}`) : null),
    btn);
}
