// Remediation: plans the Analyst proposes, the records of what was changed (with evidence and rollback) and the
// playbook library. This first version only lists plan ids; feature/analyst-remediation fills it in.
import { h } from './util.js';

export const loadRemediation = async () => {};
export const planCard = (id) => h('div', { class: 'an-plan' }, h('b', null, 'Proposed remediation '), h('small', { class: 'muted' }, id));
export const findingStatus = (f) => (f.status === 'dismissed' || f.severity === 'cleared' ? 'dismissed' : 'open');
export const recordsPanel = () => null;
export const draftsPanel = () => null;
