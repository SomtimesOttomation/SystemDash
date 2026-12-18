// Browser preview of the Analyst (dev only): a made-up agent that "investigates" with a few steps, then reports
// findings, a Runbook and a proposed remediation. ?analyst=off (not turned on), ?analyst=nokey, ?analyst=killed.
const q = new URLSearchParams(location.search);
const mode = q.get('analyst') || 'ready';
const st = { loaded: mode !== 'killed', disabled: mode === 'killed', killed: false, on: mode !== 'off', ack: mode !== 'off', hasKey: mode === 'ready', keyHint: mode === 'ready' ? 'sk-ant-...Qx7f' : '',
  review: false, model: 'claude-sonnet-5-5', models: ['claude-sonnet-5-5', 'claude-opus-5-5', 'claude-haiku-5-5'], busy: false, sid: '' };
const sessions = [];
export const plans = new Map();
let n = 0;

export function analystInit() { return st.loaded && !st.killed ? { ...st } : { loaded: false, disabled: st.disabled || st.killed, killed: st.killed }; }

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
    case 'analyst.kill': if (!a.confirmed) throw new Error('Confirm first.'); st.killed = true; st.on = false; st.busy = false; return { loaded: false, disabled: true, killed: true };
    case 'analyst.reenable': st.killed = false; return { ...st };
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
  return remediationRequest(cmd, a, emit, host);
}

// ---- remediation (plans, records, playbooks) ----
const records = [];
const drafts = [{ id: 'onedrive-startup-off', title: 'Stop OneDrive starting with Windows', description: 'Disables the OneDrive startup entry for this user (HKCU Run, StartupApproved).', risk: 'low', reason: 'OneDrive starts with Windows but is never signed in.', checks: ['startup'], params: {},
  test: "$b = (Get-ItemProperty 'HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\Run' -Name OneDrive -ErrorAction SilentlyContinue).OneDrive\n@{ present = -not ($b -and ($b[0] -band 1)); evidence = 'OneDrive startup: ' + $(if ($b -and ($b[0] -band 1)) { 'disabled' } else { 'enabled' }) }",
  apply: "# same as the built-in startup-disable, for OneDrive only\n...", rollback: "...", lint: { blocked: [], warnings: [] } }];
const playbooks = [
  { id: 'gamebar-capture-off', title: 'Turn off Game Bar background capture', description: 'Stops the DCOM 10029 / 10010 timeouts from AppCaptureShell and BcastDVRUserService.', risk: 'low', undo: true, source: 'built-in', ok: true },
  { id: 'startup-disable', title: 'Stop an app starting with Windows', description: 'Disables one of this user\u2019s startup items the same way Task Manager does.', risk: 'low', undo: true, source: 'built-in', ok: true },
  { id: 'temp-cleanup', title: 'Clear old temporary files', description: 'Moves old %TEMP% files into a quarantine that is emptied after 7 days.', risk: 'low', undo: true, source: 'built-in', ok: true },
  { id: 'explorer-restart', title: 'Restart Windows Explorer', description: 'Restarts the taskbar, Start menu and desktop.', risk: 'low', undo: false, source: 'built-in', ok: true }];
let busy = false;
function remediationRequest(cmd, a, emit, host) {
  switch (cmd) {
    case 'remediation.list': return { plans: [...plans.values()], records, drafts, playbooks, busy, available: true };
    case 'remediation.dismiss': { const p = plans.get(a.planId); p.status = 'dismissed'; return p; }
    case 'remediation.apply': {
      if (!a.confirmed) throw new Error('Confirm the plan first.');
      if (host.halted) throw new Error('SystemDash is paused. Resume first.');
      const p = plans.get(a.planId); p.status = 'approved'; busy = true;
      const t0 = new Date();
      const r = { id: `r${t0.toISOString().replace(/\D/g, '').slice(0, 14)}a1b2`, plan: p.id, session: p.session, finding: p.finding, why: p.why, expected: p.expected, playbook: p.playbook, playbookTitle: p.playbookTitle,
        playbookHash: '3f9c2a7be1d04c55a8e1', params: p.params, status: 'applying', started: t0.toISOString(), applied: null, before: null, after: null, checks: [], changed: '', undo: true, watchUntil: null, verifications: [], rollback: null, error: '', log: [] };
      records.unshift(r);
      setTimeout(() => emit('remediation', { type: 'record', record: r }), 100);
      setTimeout(() => {
        Object.assign(r, { status: 'remediated', applied: t0.toISOString(), watchUntil: new Date(t0.getTime() + 864e5).toISOString(),
          before: { at: t0.toISOString(), present: true, evidence: 'AppCaptureEnabled = 1; GameDVR_Enabled = not set (on); Game Bar DCOM timeouts since 2026-12-10 21:00: 14' },
          changed: 'AppCaptureEnabled 1 -> 0; GameDVR_Enabled (not set) -> 0',
          after: { at: new Date().toISOString(), present: false, evidence: 'AppCaptureEnabled = 0; GameDVR_Enabled = 0; Game Bar DCOM timeouts since applying: 0' },
          checks: [{ id: 'events', before: { critical: 0, warning: 2 }, after: { critical: 0, warning: 1 } }],
          log: [{ at: t0.toISOString(), text: 'Before: AppCaptureEnabled = 1 ...' }, { at: t0.toISOString(), text: 'Changed: AppCaptureEnabled 1 -> 0; GameDVR_Enabled (not set) -> 0' }, { at: new Date().toISOString(), text: 'Re-ran the events check' }] });
        p.status = 'applied'; p.record = r.id; busy = false;
        emit('remediation', { type: 'record', record: r }); emit('remediation', { type: 'plan', plan: p });
      }, 1500);
      return { started: true };
    }
    case 'remediation.verify': { const r = records.find((x) => x.id === a.recordId); r.verifications.push({ at: new Date().toISOString(), present: false, evidence: 'Game Bar DCOM timeouts since applying: 0' }); setTimeout(() => emit('remediation', { type: 'record', record: r }), 300); return true; }
    case 'remediation.rollback': { const r = records.find((x) => x.id === a.recordId); setTimeout(() => { r.status = 'rolled-back'; r.rollback = { at: new Date().toISOString(), restored: 'AppCaptureEnabled back to 1; GameDVR_Enabled back to not set', by: 'you' }; emit('remediation', { type: 'record', record: r }); }, 500); return true; }
    case 'remediation.rollbackAll': { let ok = 0; records.forEach((r) => { if (r.undo && ['remediated', 'verified', 'recurred', 'did-not-stick'].includes(r.status)) { r.status = 'rolled-back'; r.rollback = { at: new Date().toISOString(), restored: 'Restored', by: 'Roll back all' }; ok++; } }); setTimeout(() => emit('remediation', { type: 'rollbackAll', ok, failed: 0 }), 400); return true; }
    case 'cve.list': return {};
    case 'cve.verify': {
      const chrome = a.cve === 'CVE-2026-11742';
      setTimeout(() => emit('cve', chrome
        ? { cve: a.cve, product: a.product, version: a.version, verdict: 'confirmed', label: 'Confirmed exposure', fixedIn: '131.0.6778.108', reason: `Version ${a.version} is inside a range NVD lists as affected. Fixed in 131.0.6778.108.`, evidence: ['NVD status: Analyzed, last modified 2026-12-05', 'NVD lists: google chrome', 'chrome: affected before 131.0.6778.108 -> this version IS affected', `Installed: ${a.version}`], source: 'NVD (National Vulnerability Database)', at: new Date().toISOString() }
        : { cve: a.cve, product: a.product, version: a.version, verdict: 'not-exposed', label: 'Not exposed (patched)', reason: `Version ${a.version} is outside every range NVD lists as affected.`, evidence: ['NVD status: Analyzed', 'NVD lists: 7-zip 7-zip', '7-zip: affected before 24.07 -> this version is not', `Installed: ${a.version}`], source: 'NVD (National Vulnerability Database)', at: new Date().toISOString() }), 900);
      return true;
    }
    case 'playbook.approve': { if (!a.confirmed) throw new Error('Confirm that you reviewed the scripts first.'); const i = drafts.findIndex((d) => d.id === a.id); const d = drafts.splice(i, 1)[0]; playbooks.push({ ...d, undo: true, source: 'approved', ok: true }); return true; }
    case 'playbook.reject': { const i = drafts.findIndex((d) => d.id === a.id); if (i >= 0) drafts.splice(i, 1); return true; }
    case 'playbook.remove': { const i = playbooks.findIndex((d) => d.id === a.id); if (i >= 0) playbooks.splice(i, 1); return true; }
    default: throw new Error(`unknown command: ${cmd}`);
  }
}
