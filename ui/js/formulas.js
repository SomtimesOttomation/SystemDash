// Hover cards: every metric and abbreviation explains itself. NBADash's calc() mechanism (copied from its
// formulas.js): mark an element with calc('key') and hovering or focusing it shows the card. The backend's checks put
// the same keys on rows, columns, facts and issues (c: 'freepct'), so a value explains itself wherever it shows.
import { h } from './util.js';

// key -> () => { title, formula, why, note? }
const D = (title, formula, why, note) => () => ({ title, formula, why, note });
const DEFS = {
  // severities and check states
  critical: D('Critical', 'Something that can lose data or crash the PC', 'Fix these first: a disk failing or full, recent crashes, fatal hardware errors.'),
  warning: D('Warning', 'Something not working as it should', 'Worth fixing soon: failed updates, devices with problems, services that stopped with an error.'),
  info: D('Info', 'Worth knowing, not a fault', 'Long uptime, old drivers, many startup apps. Not counted on the launcher badge.'),
  needsadmin: D('Needs admin', 'Windows only answers this for administrators', 'SystemDash runs as a normal user and never asks to elevate, so these readings are skipped rather than forced.'),
  badge: D('Issues on the tab', 'Issues = critical + warning', 'The number DashLauncher shows on the tab. Info items are left out so the badge stays meaningful.'),

  // live counters
  cpu: D('CPU use', 'CPU % = time the processor was busy / elapsed time', 'Averaged over all logical processors. Short peaks are normal; long stretches near 100% make everything slow.'),
  perf: D('Effective clock', 'Clock = base clock x processor performance %', 'Above 100% means the CPU is boosting above its base clock. Windows reports this as "% Processor Performance".'),
  diskbusy: D('Disk busy', 'Busy % = 100 - idle time %', 'How much of the time at least one disk was working. Near 100% for long means the disk is the bottleneck.'),
  netrate: D('Network rate', 'Bytes per second, all adapters added together', 'Both directions. Virtual adapters (VPN, Hyper-V) are counted too, so traffic can appear twice.'),
  gpu3d: D('GPU 3D use', 'GPU % = busy time of the 3D engine, all processes added', 'The engine games and most apps draw with. Video decode and copy engines are not included.'),
  livesecs: D('Live interval', 'One reading every N seconds (1-10)', 'Live counters only run while this tab is visible and the open page shows them, and stop when paused.'),

  // Windows
  uptime: D('Uptime', 'Uptime = now - last boot', 'With Fast Startup on, "Shut down" does not reset it; only Restart does. Some updates only finish after a restart.'),
  secureboot: D('Secure Boot', 'UEFI setting, read from the registry', 'Stops unsigned boot loaders and drivers from loading before Windows. Required by Windows 11.'),
  reboot: D('Restart pending', 'Windows servicing or Windows Update left a "reboot required" flag', 'Updates that need a restart are not finished until you restart.'),

  // CPU and memory
  baseclock: D('Base clock', 'The CPU\'s rated base frequency (WMI MaxClockSpeed)', 'Modern CPUs boost above it when there is headroom; the live "effective clock" shows the actual speed.'),
  curclock: D('Clock now (WMI)', 'WMI CurrentClockSpeed', 'Often just repeats the base clock. The live effective clock is more accurate.'),
  threads: D('Logical processors', 'Logical = cores x threads per core', 'With SMT / Hyper-Threading each core runs two threads.'),
  virt: D('Virtualization', 'VT-x / AMD-V switched on in the BIOS', 'Needed for Hyper-V, WSL 2 and Windows Sandbox. Shows as off while Hyper-V itself uses it.'),
  cpuload: D('Load when checked', 'One WMI reading at the moment the check ran', 'A snapshot, not an average. The live counter is the better view.'),
  memuse: D('Memory in use', 'In use % = (usable - free) / usable', 'Windows uses spare memory as cache, which counts as free. Constantly above 90% means it is short of memory.'),
  memusable: D('Usable memory', 'Installed - memory reserved by hardware (integrated graphics, firmware)', 'A few hundred MB less than installed is normal; much less can mean a module is not detected.'),
  commit: D('Committed memory', 'Committed = memory programs have reserved / RAM + page file', 'When committed reaches the limit, programs fail to get memory even if RAM looks free.'),
  memspeed: D('Memory speed', 'MT/s = mega-transfers per second (DDR: twice the clock)', 'Running below the rated speed usually means the XMP/EXPO profile is off in the BIOS. Off is the stable default; on is faster but can cause crashes if the system cannot hold it.'),
  pagepeak: D('Page file peak', 'Highest page-file use since the last boot', 'A peak near the size means Windows ran short of memory at some point.'),

  // storage
  freepct: D('Free space', 'Free % = free / size', 'Below 15% Windows Update and temporary files can run out of room; below 5% things start failing.'),
  diskhealth: D('Disk health', 'Windows Storage health status (Healthy, Warning, Unhealthy)', 'Comes from the disk\'s own self-checks. Anything but Healthy: back up first.'),
  wear: D('Wear', 'Wear % = share of the SSD\'s rated write endurance used', 'Needs admin to read. 100% does not mean dead, but the maker no longer promises reliability.'),
  smart: D('SMART prediction', 'The drive\'s own failure prediction flag', 'When set, the drive expects to fail soon.'),

  // GPU, network, battery
  linkspeed: D('Link speed', 'The negotiated connection speed of the adapter', 'For Wi-Fi it changes with signal. A wired link at 100 Mbps on a gigabit network often means a bad cable or port.'),
  wifisignal: D('Wi-Fi signal', 'Signal quality %, as Windows reports it', 'Below about 40% expect slower and less stable connections.'),
  batwear: D('Battery wear', 'Wear % = 1 - full-charge capacity / design capacity', 'Batteries lose capacity with age and charge cycles. Past about 30% the drop in run time is noticeable.'),

  // startup and services
  startupcount: D('Startup apps', 'Run keys + Startup folders + log-on / boot tasks (outside \\Microsoft\\)', 'Each one adds to sign-in time and runs in the background. Turn them off in Task Manager > Startup apps.'),
  svcstopped: D('Automatic but stopped', 'Start type Automatic, state not Running', 'Some do this by design (trigger-start, run-once). Only ones that stopped with an error count as an issue.'),
  svctrigger: D('Trigger start', 'The service starts when an event happens and stops when idle', 'Normal for these to be stopped.'),
  svcexit: D('Exit code', 'The code the service gave when it stopped', '0 means it stopped normally. Anything else means it failed; the event log usually says why.'),

  // stability
  bootcause: D('Last restart cause', 'From events 1074 (planned), 6008 and Kernel-Power 41 (unexpected) around the last boot', 'Planned restarts name the program that asked for them. Unexpected ones are crashes, power loss or a held power button.'),
  wakesrc: D('Wake source', 'Power-Troubleshooter event 1', 'What woke the PC from sleep: a device (mouse, network card), a timer or the power button.'),
  crash: D('Crashes', 'Blue screens (BugCheck 1001) + restarts without a clean shutdown (Kernel-Power 41)', 'One is bad luck; several in a week is a pattern worth chasing.'),
  varied: D('Varied stop codes', 'Different blue-screen codes in the same period', 'One code over and over points at one driver. Many different codes are typical of unstable memory or CPU tuning (XMP/EXPO, PBO, undervolting).'),
  whea: D('Hardware errors (WHEA)', 'Windows Hardware Error Architecture events', 'Corrected errors were fixed on the fly; fatal ones stop the PC. Repeats on the same component are the useful clue.'),
  apic: D('APIC ID', 'Identifies the logical processor that reported the error', 'The same APIC ID every time points at one unstable core, typical of a Curve Optimizer or undervolt value that is too aggressive for that core.'),
  tdr: D('Display driver timeout', 'Event 4101: the graphics driver stopped responding and Windows reset it', 'Usually a driver bug or an unstable GPU overclock.'),
  dumps: D('Crash dumps', 'Files in Minidump and LiveKernelReports', 'Open them with WinDbg (!analyze -v) to see the driver that crashed. Reading the folders needs admin on most PCs.'),

  // devices and drivers
  devcode: D('Device Manager code', 'Configuration Manager error code', 'The same code Device Manager shows. 10 = cannot start, 28 = no driver, 43 = stopped after reporting problems. Code 45 (not connected) is ignored.'),
  signed: D('Signed driver', 'The driver carries a valid digital signature', 'Unsigned drivers are not checked by Microsoft and are a common cause of crashes.'),
  drvage: D('Driver age', 'Age = today - driver date, in years', 'Microsoft\'s own drivers carry a fixed 2006 date, so they are left out.'),
  swupdates: D('Apps with updates', 'Apps WinGet says have a newer version, minus the ones you hid', 'Out-of-date apps are the most common way in for attackers. SystemDash only warns; update with UniGetUI or WinGet.'),
  pins: D('Hidden by your ignores', 'WinGet pins + UniGetUI ignored updates + game-launcher apps + versions that are not newer', 'SystemDash respects what you already told WinGet or UniGetUI to skip, so it does not nag about them.'),
  wingetterms: D('WinGet terms', 'WinGet asks once to accept Microsoft\'s source terms', 'SystemDash never accepts terms for you. Run "winget list" in a terminal once and accept them yourself.'),
  kev: D('Known exploited (CISA)', 'Out-of-date app + a recent entry for it in CISA\'s Known Exploited Vulnerabilities list', 'CISA lists vulnerabilities attackers are using right now. A match means: update this app first. It is matched by maker and product name, so treat it as possible exposure, not proof.', 'The list is downloaded at most once a day, only when you press Check for updates.'),
  patchtuesday: D('This month\'s security update', 'Patch Tuesday = second Tuesday of the month; a cumulative update should be installed within a week of it', 'Microsoft ships Windows security fixes on Patch Tuesday. Missing it leaves known holes open.'),
  hwinfo: D('HWiNFO sensors', 'Read from HWiNFO\'s shared memory, else its Gadget values', 'Only while the Sensors page is open, at the live interval. HWiNFO must be running and sharing.'),
  appsize: D('App size', 'The size the installer recorded', 'Often missing or out of date; not a measurement.'),
};

export const hasFormula = (key) => !!DEFS[key];

// Attributes to mark an element: h('span', { ...calc('freepct') }, 'Free %')
export const calc = (key) => (DEFS[key] ? { 'data-calc': key, tabindex: 0, class: 'calc' } : {});

let tip = null;
function show(el) {
  const d = DEFS[el.dataset.calc]; if (!d) return;
  const c = d();
  if (!tip) { tip = h('div', { class: 'calc-tip', role: 'tooltip' }); document.body.append(tip); }
  tip.replaceChildren(h('b', null, c.title), h('pre', null, c.formula), h('p', null, c.why), c.note ? h('small', null, c.note) : null);
  tip.style.display = 'block';
  const r = el.getBoundingClientRect(), tw = tip.offsetWidth, th = tip.offsetHeight;
  const x = Math.min(window.innerWidth - tw - 10, Math.max(10, r.left + r.width / 2 - tw / 2));
  let y = r.bottom + 8; if (y + th > window.innerHeight - 10) y = Math.max(10, r.top - th - 8);
  tip.style.left = `${x}px`; tip.style.top = `${y}px`;
}
const hide = () => { if (tip) tip.style.display = 'none'; };

export function installCalcTips() {
  document.addEventListener('mouseover', (e) => { const el = e.target.closest && e.target.closest('[data-calc]'); if (el) show(el); else hide(); });
  document.addEventListener('focusin', (e) => { const el = e.target.closest && e.target.closest('[data-calc]'); if (el) show(el); });
  document.addEventListener('focusout', hide);
  window.addEventListener('scroll', hide, true);
  window.addEventListener('hashchange', hide);
}
