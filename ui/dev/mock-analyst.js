// Browser preview of the Analyst (dev only): a made-up agent that "investigates" with a few steps, then reports
// findings, a Runbook and a proposed remediation. ?analyst=off (not turned on), ?analyst=nokey, ?analyst=killed.
const q = new URLSearchParams(location.search);
const mode = q.get('analyst') || 'ready';
const st = { loaded: mode !== 'killed', disabled: mode === 'killed', killed: false, on: mode !== 'off', ack: mode !== 'off', hasKey: mode === 'ready', keyHint: mode === 'ready' ? 'sk-ant-...Qx7f' : '',
  review: false, model: 'claude-sonnet-5-5', models: ['claude-sonnet-5-5', 'claude-opus-5-5', 'claude-haiku-5-5'], busy: false, sid: '' };
const sessions = [];
export const plans = new Map();
let n = 0;

export function analystInit() { return st.loaded ? { ...st } : { loaded: false, disabled: st.disabled, killed: false }; }

const iso = (minsAgo = 0) => new Date(Date.now() - minsAgo * 60000).toISOString();
function seed() {
  if (sessions.length || mode !== 'ready' || q.has('fresh')) return;
  const p = { id: 'p-seed1', session: 's-seed', created: iso(50), status: 'pending', finding: 'Game Bar background capture is timing out', playbook: 'gamebar-capture-off', playbookTitle: 'Turn off Game Bar background capture',
    risk: 'low', undo: true, params: {}, why: 'Background capture asks BcastDVRUserService for a session while it is still stopping; with capture off, nothing asks.', expected: 'No DCOM 10029 / 10010 events naming AppCaptureShell or BcastDVR in the next 24 hours.',
    steps: ['Set HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\GameDVR AppCaptureEnabled to 0', 'Set HKCU\\System\\GameConfigStore GameDVR_Enabled to 0', 'Re-run the Recent errors check'] };
  plans.set(p.id, p);
  sessions.push({ id: 's-seed', kind: 'review', question: 'Health review', started: iso(52), finished: iso(50), status: 'done', model: st.model, error: '', calls: 6, usage: { input: 18342, output: 2210 },
    answer: 'Two things matter on this PC. The unexpected restart on Dec 12 lines up with repeated WHEA-Logger 19 cache errors on one core in the days before it, which points at an unstable CPU tuning (PBO or Curve Optimizer) rather than Windows. The 14 DCOM 10029 errors are harmless noise from Game Bar background capture; turning capture off stops them. The Chrome CVE warning is real: your build is older than the fixed version, so update Chrome first.',
    findings: [
      { id: 'f1', severity: 'critical', title: 'Unexpected restart likely caused by CPU instability', cause: 'Corrected machine-check errors on APIC 12 (one core) before a Kernel-Power 41 with no bugcheck. Typical of a Curve Optimizer offset that is too aggressive. Fairly confident.', evidence: ['Kernel-Power 41 on 2026-12-12 21:14, BugcheckCode 0', 'WHEA-Logger 19 x 11 in 7 days, all APIC ID 12, Cache Hierarchy Error', 'No disk, driver or GPU errors around the restart'], checks: ['stability'], status: 'open' },
      { id: 'f2', severity: 'warning', title: 'Game Bar background capture is timing out', cause: 'DCOM 10029 for Windows.Media.Capture.Internal.AppCaptureShell waiting for BcastDVRUserService. Harmless, but noisy.', evidence: ['DCOM 10029 x 14 in 7 days, last 2026-12-14 22:40', 'GameDVR AppCaptureEnabled = 1'], checks: ['events'], status: 'open' },
      { id: 'f3', severity: 'cleared', title: 'Edge CVE warning is a false alarm', cause: 'NVD lists the CVE as fixed in 143.0.3650.66; this PC runs 143.0.3650.80.', evidence: ['Installed msedge 143.0.3650.80', 'NVD affected: versions before 143.0.3650.66'], checks: ['software'], status: 'dismissed' }],
    plans: ['p-seed1'],
    runbooks: [{ id: 'r1', finding: 'Unexpected restart likely caused by CPU instability', title: 'Back off the CPU tuning in the BIOS', needsAdmin: true, risk: 'medium',
      steps: [{ text: 'Restart into the BIOS (press Del while the PC starts).' }, { text: 'Under Overclocking > Precision Boost Overdrive > Curve Optimizer, raise the negative offset for the worst core by 5 (e.g. -25 to -20), or set all cores to -15.' },
        { text: 'Save and exit, then run a stability test for 30 minutes.', command: 'mdsched.exe' }, { text: 'Use the PC normally for a few days.' }],
      verify: 'No new WHEA-Logger 19 events on the Stability page for 3 days.' }],
    steps: [] });
}

function finish(sid, kind, question) {
  const s = sessions.find((x) => x.id === sid);
  Object.assign(s, { status: 'done', finished: iso(), calls: 4, usage: { input: 9200 + Math.round(Math.random() * 4000), output: 900 },
    answer: kind === 'review' ? 'Nothing new since the last review: the CPU instability finding still stands and the Game Bar remediation is waiting for your approval.'
      : `About "${question}": the most recent restart was unexpected (Kernel-Power 41) and matches the CPU instability finding from the earlier review. No updates or drivers were installed around that time.`,
    findings: kind === 'review' ? [] : [{ id: `f${++n}`, severity: 'warning', title: 'Restart matches the earlier CPU finding', cause: 'Same pattern as before: WHEA 19 on one core, then a hard reset.', evidence: ['Kernel-Power 41 at 2026-12-12 21:14', 'WHEA-Logger 19 x 2 in the hour before'], checks: ['stability'], status: 'open' }] });
  st.busy = false; st.sid = '';
  return s;
}

export async function analystRequest(cmd, a, emit, host) {
  seed();
  const need = () => { if (!st.on) throw new Error('Analyst is off. Turn it on in Settings > Analyst.'); if (!st.hasKey) throw new Error('Add your Anthropic API key in Settings > Analyst first.'); if (host.halted) throw new Error('SystemDash is paused. Resume first.'); if (st.busy) throw new Error('Analyst is already working on something.'); };
  switch (cmd) {
    case 'analyst.status': return analystInit();
    case 'analyst.sessions': return sessions;
    case 'analyst.enable': if (!a.ack) throw new Error('Read and accept the warning first.'); st.on = true; st.ack = true; return { ...st };
    case 'analyst.off': st.on = false; return { ...st };
    case 'analyst.key.set': if (!/^sk-ant-[\w-]{20,}$/.test(a.key || '')) throw new Error('That does not look like an Anthropic API key (it starts with sk-ant-).'); st.hasKey = true; st.keyHint = `sk-ant-...${a.key.slice(-4)}`; return { ...st };
    case 'analyst.key.clear': st.hasKey = false; st.keyHint = ''; return { ...st };
    case 'analyst.model': st.model = a.model; return { ...st };
    case 'analyst.review.auto': st.review = !!a.on; return { ...st };
    case 'analyst.cancel': {
      const s = sessions.find((x) => x.id === st.sid);
      if (s) { s.status = 'stopped'; s.finished = iso(); emit('analyst', { type: 'session', session: s }); }
      st.busy = false; st.sid = ''; return true;
    }
    case 'analyst.ask': case 'analyst.review': {
      need();
      const kind = cmd === 'analyst.review' ? 'review' : 'ask';
      const sid = `s${Date.now()}`;
      const s = { id: sid, kind, question: kind === 'review' ? 'Health review' : a.question, started: iso(), finished: null, status: 'working', model: st.model, answer: '', error: '', findings: [], plans: [], runbooks: [], steps: [], usage: { input: 0, output: 0 } };
      sessions.unshift(s); st.busy = true; st.sid = sid;
      emit('analyst', { type: 'session', session: s });
      const steps = ['Looking into it', 'Reading: get overview', 'Reading: query events System', 'Query: WHEA errors per APIC id in the last 7 days', 'Finding: restart matches the earlier CPU finding'];
      steps.forEach((t, i) => setTimeout(() => { if (s.status === 'working') emit('analyst', { type: 'step', sid, text: t }); }, 300 + i * 450));
      setTimeout(() => { if (s.status === 'working') emit('analyst', { type: 'session', session: finish(sid, kind, a.question) }); }, 300 + steps.length * 450 + 300);
      return { sid };
    }
    default: break;
  }
  if (globalThis.__mockRemediation) return globalThis.__mockRemediation(cmd, a, emit, host);
  throw new Error(`unknown command: ${cmd}`);
}
