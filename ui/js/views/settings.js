// Settings: NBADash's overlay with tabs. General (theme, updates), Live counters, Diagnostics (runs, the opt-in
// automatic re-run, saved results, export) and Data (what is read, traffic details).
import * as S from '../store.js';
import { h, ago } from '../util.js';
import { calc } from '../formulas.js';
import { openUpdate } from './update.js';
import { openTraffic } from './traffic.js';
import { openReport } from './report.js';
import { analystTab } from './analyst-settings.js';

function overlay(content) {
  const root = document.getElementById('overlay-root');
  const close = () => { root.replaceChildren(); document.removeEventListener('keydown', esc); };
  const esc = (e) => { if (e.key === 'Escape') close(); };
  document.addEventListener('keydown', esc);
  const o = h('div', { class: 'overlay', onclick: (e) => { if (e.target === o) close(); } }, h('div', { class: 'card modal' }, content(close)));
  root.replaceChildren(o);
  return close;
}
export { overlay };

const TAB_KEY = 'sysdash.settingsTab';
const TABS = [['general', 'General'], ['live', 'Live counters'], ['diag', 'Diagnostics'], ['analyst', 'Analyst'], ['data', 'Data']];
let settingsTab = 'general';
try { const v = localStorage.getItem(TAB_KEY); if (TABS.some(([k]) => k === v)) settingsTab = v; } catch (e) { /* ignore */ }

const hr = () => h('hr', { style: { border: 0, borderTop: '1px solid var(--line)' } });

function generalTab(close, repaint) {
  const s = S.state.settings;
  return [
    S.inLauncher()
      ? h('p', null, h('b', null, 'Theme '), h('small', null, 'Follows DashLauncher.'))
      : h('p', null, h('b', null, 'Theme '),
        [['system', 'System'], ['light', 'Light'], ['dark', 'Dark']].map(([t, label]) => h('button', { class: `btn ${s.theme === t ? 'primary' : ''}`, type: 'button', style: { marginRight: '6px' }, onclick: () => { S.saveSettings({ theme: t }); repaint(); } }, label))),
    hr(),
    h('p', null, h('b', null, 'Check for Updates')),
    h('p', null, h('label', null, h('input', { type: 'checkbox', checked: s.updateCheck ? true : null, onchange: (e) => S.saveSettings({ updateCheck: e.target.checked }) }),
      ' Check GitHub for a new version when the app starts '), h('button', { class: 'btn', type: 'button', style: { marginLeft: '8px' }, onclick: () => { close(); openUpdate(); } }, `v${S.state.version || '?'} - Check for updates`)),
    h('p', null, h('small', null, 'Besides this, SystemDash only goes online when you press a button: Check for updates on the Updates page, or Analyst if you turn it on. Everything else is read from this PC.')),
  ];
}

function liveTab(repaint) {
  const s = S.state.settings;
  const secs = h('input', { type: 'number', min: 1, max: 10, step: 1, value: s.liveSeconds, class: 'tune-input', onchange: (e) => S.saveSettings({ liveSeconds: Number(e.target.value) }).then(repaint) });
  return [
    h('p', null, h('label', null, h('input', { type: 'checkbox', checked: s.liveOn ? true : null, onchange: (e) => S.saveSettings({ liveOn: e.target.checked }).then(repaint) }), ' Show live counters (CPU, memory, disk, network, GPU)')),
    h('p', null, h('span', calc('livesecs'), 'One reading every '), secs, ' seconds.'),
    h('p', null, h('small', null, 'Light readings from Windows performance counters. They only run while this tab is visible and the open page shows them, and stop when you pause (the status button) or DashLauncher’s stop button is pressed.')),
  ];
}

// Automatic re-runs of the full diagnostics: off by default; turning them on needs the warning acknowledged.
let confirming = false;
function autoPanel() {
  const box = h('div');
  const paint = () => {
    const s = S.state.settings;
    if (!s.autoRun) {
      const ack = h('input', { type: 'checkbox' });
      const go = h('button', { class: 'btn primary', type: 'button', disabled: true, onclick: () => { S.saveSettings({ autoRun: true }, true).catch(() => {}); confirming = false; paint(); } }, 'Turn on automatic runs');
      ack.addEventListener('change', () => { go.disabled = !ack.checked; });
      box.replaceChildren(
        h('p', null, h('b', null, 'Diagnostics: manual '), h('small', null, 'Checks only run when you press Run diagnostics, Re-check or Refresh (F5).')),
        confirming
          ? h('div', { class: 'card pad warn' },
              h('b', null, 'Before you turn this on'),
              h('p', null, 'A full run reads WMI, the event logs, drivers and Windows Update history. Each run uses some CPU and disk for 10 to 40 seconds, which you may notice in games or other heavy work. Runs only happen while this tab is visible.'),
              h('label', null, ack, ' I understand'),
              h('div', { style: { marginTop: '8px', display: 'flex', gap: '8px' } }, go, h('button', { class: 'btn', type: 'button', onclick: () => { confirming = false; paint(); } }, 'Cancel')))
          : h('button', { class: 'btn', type: 'button', onclick: () => { confirming = true; paint(); } }, 'Enable automatic runs…'));
      return;
    }
    const mins = h('input', { type: 'number', min: 15, max: 1440, step: 15, value: s.autoRunMinutes, class: 'tune-input', onchange: (e) => S.saveSettings({ autoRunMinutes: Number(e.target.value) }) });
    box.replaceChildren(
      h('p', null, h('b', null, 'Diagnostics: automatic '), h('button', { class: 'btn', type: 'button', style: { marginLeft: '8px' }, onclick: () => { S.saveSettings({ autoRun: false }); paint(); } }, 'Switch back to manual')),
      h('p', null, 'Run every check every ', mins, ' minutes (15 to 1440) while this tab is visible.'));
  };
  paint();
  return box;
}

function runPanel() {
  const box = h('div', { class: 'syncpanel' });
  const paint = () => {
    if (!box.isConnected && box.dataset.mounted) { unsub(); return; }
    box.dataset.mounted = '1';
    const sy = S.state.sync;
    const status = sy.running
      ? h('div', null, h('b', null, `${sy.pct ? sy.pct + '% · ' : ''}${sy.text || 'Starting...'}`), h('div', { class: 'bar' }, h('i', { style: { width: `${sy.pct || 3}%` } })), h('button', { class: 'btn', type: 'button', onclick: () => S.cancelRun() }, 'Stop run'))
      : h('small', null, sy.summary ? `Last run: ${sy.summary}` : `Last run ${sy.lastRun ? ago(Date.parse(sy.lastRun)) : S.checkedAt() ? ago(S.checkedAt()) : 'never'}`);
    box.replaceChildren(
      h('div', { style: { display: 'flex', gap: '8px', flexWrap: 'wrap' } },
        h('button', { class: 'btn primary', type: 'button', disabled: sy.running || S.state.halted ? true : null, onclick: () => S.runAll().catch((e) => alert(e.message)) }, 'Run diagnostics'),
        h('button', { class: 'btn', type: 'button', disabled: S.anyResults() ? null : true, onclick: openReport }, 'Export report…')),
      h('div', { style: { marginTop: '10px', minHeight: '38px' } }, status));
  };
  const unsub = S.subscribe((t) => { if (t.has('sync') || t.has('checks')) paint(); });
  paint();
  return box;
}

function diagTab() {
  return [
    h('p', null, h('b', null, 'Run diagnostics '), h('small', null, 'Every check, one at a time. Progress shows in the strip under the top bar and on the launcher’s tab.')),
    runPanel(), hr(), autoPanel(), hr(),
    h('p', null, h('b', null, 'Saved results ')),
    h('p', null, h('small', null, 'The last result of each check is kept on this PC (in %LOCALAPPDATA%\\SystemDash), so the overview shows at once next time.')),
    h('p', null, h('button', { class: 'btn', type: 'button', onclick: () => { if (confirm('Forget every saved result? Nothing on the PC is changed.')) S.clearSaved(); } }, 'Forget saved results')),
  ];
}

function dataTab() {
  return [
    h('p', null, h('b', null, 'What SystemDash reads')),
    h('ul', null,
      h('li', null, 'This PC only: CIM/WMI, performance counters, the System and Application event logs, the registry (startup apps, installed apps), Windows Update history.'),
      h('li', null, 'As a normal user: anything Windows only shows to administrators is marked "Needs admin" and skipped. SystemDash never asks to elevate.'),
      h('li', null, 'Read-only: nothing is changed, stopped, removed or "fixed", unless you turn on Analyst and press Remediate on one of its plans (each change can be rolled back).'),
      h('li', null, 'Sensors: what HWiNFO shares (shared memory or HWiNFO Gadget), only while the Sensors page is open. Never changes fans, clocks or voltages.'),
      h('li', null, 'Never: product keys, passwords or the Security event log.'),
      h('li', null, 'Analyst (optional, off by default): when you use it, redacted information about this PC goes to Anthropic\u2019s API with your own key. See Settings > Analyst.'),
      h('li', null, 'Online, only when you press a button: WinGet asks Microsoft\u2019s app catalog for newer versions and CISA\u2019s known-exploited list is downloaded (Check for updates, at most daily), and GitHub for SystemDash\u2019s own update check. Run diagnostics stays on this PC.')),
    h('p', null, h('button', { class: 'btn', type: 'button', onclick: () => openTraffic() }, 'Traffic details')),
  ];
}

export function openSettings(tab) {
  if (typeof tab === 'string' && TABS.some(([k]) => k === tab)) settingsTab = tab;
  overlay((close) => {
    const body = h('div', { class: 'settings-body', role: 'tabpanel' });
    const tabs = h('div', { class: 'seg settings-tabs', role: 'tablist', 'aria-label': 'Settings sections' });
    const paint = () => {
      tabs.replaceChildren(...TABS.map(([k, label]) => h('button', {
        type: 'button', role: 'tab', 'aria-selected': settingsTab === k ? 'true' : 'false', class: settingsTab === k ? 'active' : '',
        onclick: () => { settingsTab = k; try { localStorage.setItem(TAB_KEY, k); } catch (e) { /* ignore */ } paint(); } }, label)));
      body.replaceChildren(...(settingsTab === 'analyst' ? analystTab(paint) : settingsTab === 'live' ? liveTab(paint) : settingsTab === 'diag' ? diagTab() : settingsTab === 'data' ? dataTab() : generalTab(close, paint)));
    };
    paint();
    return h('div', null,
      h('h2', null, 'Settings'),
      tabs,
      body,
      h('p', { style: { textAlign: 'right' } }, h('button', { class: 'btn primary', type: 'button', onclick: close }, 'Done')));
  });
}
