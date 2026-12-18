// Browser preview host, like NBADash's ui/dev/mock.js: serve the ui folder (for example `python -m http.server` in
// ui) and open index.html: the page runs without PowerShell or WebView2, against a made-up PC. Dev only: the real
// host never loads this file. Add ?theme=dark, ?glass=1 (with &frost=0.3) or ?empty=1 (nothing checked yet).
import { analystRequest, analystInit } from './mock-analyst.js';
let emit = () => {};
export function attach(fn) { emit = fn; }

const q = new URLSearchParams(location.search);
const settings = { theme: q.get('theme') || 'system', updateCheck: true, liveOn: true, liveSeconds: 2, autoRun: false, autoAck: false, autoRunMinutes: 60 };
const CHECKS = [['system', 'Windows', 'CIM/WMI'], ['cpu', 'CPU', 'CIM/WMI'], ['memory', 'Memory', 'CIM/WMI'], ['storage', 'Storage', 'CIM/WMI'], ['gpu', 'Graphics', 'CIM/WMI'],
  ['network', 'Network', 'CIM/WMI'], ['battery', 'Battery', 'CIM/WMI'], ['updates', 'Windows Update', 'Windows Update'], ['startup', 'Startup apps', 'Registry'], ['services', 'Services', 'CIM/WMI'],
  ['stability', 'Stability', 'Event log'], ['events', 'Recent errors', 'Event log'], ['devices', 'Devices', 'CIM/WMI'], ['drivers', 'Drivers', 'CIM/WMI'], ['apps', 'Installed apps', 'Registry'], ['software', 'Software updates', 'WinGet (online)', true]];
const saved = new Map();
const traffic = { requests: 0, bytes: 0, errors: 0, samples: 0, byKind: {}, byHost: {}, last: [] };
let halted = false, liveWanted = false, sensorsWanted = false, running = null, liveTimer = 0, namesSent = false;

// made-up HWiNFO sensors (shared-memory shape): names now and then, values every reading
const CPU = 'CPU [#0]: AMD Ryzen 7 7800X3D: Enhanced', GPU = 'GPU [#0]: NVIDIA GeForce RTX 4070 SUPER', MB = 'MSI MAG X670E TOMAHAWK WIFI (Nuvoton NCT6687D)';
const SN = [
  [CPU, 'CPU (Tctl/Tdie)', '\u00b0C', 'temp', 66, 45, 92], [CPU, 'CPU Package Power', 'W', 'power', 82, 40, 150], [CPU, 'Core Clocks (avg)', 'MHz', 'clock', 4950, 4400, 5250],
  [CPU, 'CPU Core Voltage (SVI3 TFN)', 'V', 'volt', 1.2, 1.05, 1.32], [CPU, 'Total CPU Usage', '%', 'usage', 30, 5, 100],
  ...Array.from({ length: 8 }, (_, i) => [CPU, `Core ${i} Clock (perf #${(i % 4) + 1})`, 'MHz', 'clock', 4900 + i * 20, 4300, 5250]),
  ...Array.from({ length: 8 }, (_, i) => [CPU, `Core${i} (CCD1)`, '\u00b0C', 'temp', 58 + i, 48, 90]),
  ...Array.from({ length: 8 }, (_, i) => [CPU, `Core ${i} T0 Usage`, '%', 'usage', 20 + i * 5, 0, 100]),
  [GPU, 'GPU Temperature', '\u00b0C', 'temp', 67, 50, 84], [GPU, 'GPU Hot Spot Temperature', '\u00b0C', 'temp', 79, 60, 99], [GPU, 'GPU Memory Junction Temperature', '\u00b0C', 'temp', 74, 60, 92],
  [GPU, 'GPU Clock', 'MHz', 'clock', 2715, 2400, 2850], [GPU, 'GPU Power', 'W', 'power', 196, 140, 219], [GPU, 'GPU Core Load', '%', 'usage', 92, 60, 100], [GPU, 'GPU Fan1', 'RPM', 'fan', 1640, 900, 2200],
  [MB, 'CPU', 'RPM', 'fan', 1240, 700, 2000], [MB, 'Pump', 'RPM', 'fan', 2710, 2500, 3000], [MB, 'System 1', 'RPM', 'fan', 980, 700, 1600], [MB, 'System 2', 'RPM', 'fan', 960, 700, 1600],
  [MB, 'MOS', '\u00b0C', 'temp', 57, 45, 80], [MB, '+12V', 'V', 'volt', 12.05, 11.9, 12.2],
  ['DIMM Temperature Sensor', 'DIMM[0] Temperature', '\u00b0C', 'temp', 46, 38, 55],
  ['S.M.A.R.T.: Samsung SSD 980 PRO 500GB', 'Drive Temperature', '\u00b0C', 'temp', 51, 40, 66],
  ['RTSS', 'Framerate', 'FPS', 'other', 141, 90, 165],
].map(([dev, label, unit, kind, v, lo, hi]) => ({ dev, label, unit, kind, v, lo, hi, k: `${dev}|${label}` }));
function sensorTick() {
  SN.forEach((s) => { s.v = Math.max(s.lo, Math.min(s.hi, s.v + (Math.random() - 0.5) * (s.hi - s.lo) * (s.unit === 'V' ? 0.02 : 0.12))); });
  const d = { source: 'HWiNFO shared memory', error: '', count: SN.length, sig: `5:${SN.length}`, v: SN.map((s) => Math.round(s.v * 1000) / 1000) };
  if (!namesSent) { d.names = SN.map(({ k, dev, label, unit, kind }) => ({ k, dev, label, unit, kind })); namesSent = true; }
  traffic.samples++;
  emit('sensors', d);
}

const row = (l, v, c, p) => ({ l, v: String(v ?? ''), ...(c ? { c } : {}), ...(p ? { p: true } : {}) });
const col = (k, t, o = {}) => ({ k, t, ...o });
const kv = (title, rows) => ({ kind: 'kv', title, rows });
const tbl = (title, cols, rows, o = {}) => ({ kind: 'table', title, cols, rows, ...o });
const iss = (sev, text, hint, c) => ({ sev, text, ...(hint ? { hint } : {}), ...(c ? { c } : {}) });
const ago = (d) => new Date(Date.now() - d * 86400000).toISOString().slice(0, 16).replace('T', ' ');

function build(id) {
  const r = { id, title: CHECKS.find((c) => c[0] === id)[1], facts: [], sections: [], issues: [], unavailable: [], extra: {} };
  switch (id) {
    case 'system':
      r.facts = [row('Windows', 'Windows 11 Pro 24H2'), row('Build', '26100.2605'), row('Uptime', '16d 4h 12m', 'uptime'), row('Activation', 'Activated')];
      r.sections = [kv('Windows', [row('Edition', 'Windows 11 Pro'), row('Version', '24H2'), row('Build', '26100.2605'), row('Architecture', '64-bit'), row('Installed', '2025-03-14'), row('Last boot', ago(16)), row('Uptime', '16d 4h 12m', 'uptime'), row('Computer name', 'DESKTOP-PREVIEW', '', true), row('Signed-in user', 'DESKTOP-PREVIEW\\alex', '', true), row('Domain or workgroup', 'WORKGROUP', '', true)]),
        kv('This PC', [row('Maker', 'Micro-Star International Co., Ltd.'), row('Model', 'MS-7D75'), row('Type', 'Desktop'), row('Motherboard', 'MSI MAG X670E TOMAHAWK WIFI'), row('Board serial', '07D7511_N31E123456', '', true), row('BIOS', 'American Megatrends 1.A0'), row('BIOS date', '2024-08-20'), row('Serial number', 'To be filled by O.E.M.', '', true), row('Secure Boot', 'On', 'secureboot')]),
        kv('Activation', [row('State', 'Activated'), row('Channel', 'Retail')]), kv('Restart', [row('Restart pending', 'Yes: Windows Update', 'reboot')])];
      r.issues = [iss('info', 'Up for 16 days without a restart.', 'Some updates and driver fixes only finish after a restart.', 'uptime'), iss('warning', 'A restart is pending (Windows Update).', 'Restart to finish installing updates.', 'reboot')];
      r.unavailable = [{ what: 'TPM details', why: 'Needs admin' }];
      break;
    case 'cpu':
      r.facts = [row('Model', 'AMD Ryzen 7 7800X3D 8-Core Processor'), row('Cores', '8 cores, 16 threads'), row('Base clock', '4.20 GHz', 'baseclock')];
      r.extra = { baseMHz: 4200, threads: 16 };
      r.sections = [kv('Processor', [row('Model', 'AMD Ryzen 7 7800X3D 8-Core Processor'), row('Maker', 'AuthenticAMD'), row('Cores', 8), row('Logical processors', 16, 'threads'), row('Base clock', '4.20 GHz', 'baseclock'), row('Clock now (WMI)', '4.20 GHz', 'curclock'), row('L2 cache', '8 MB'), row('L3 cache', '96 MB'), row('Socket', 'AM5'), row('Virtualization in firmware', 'On', 'virt'), row('Load when checked', '7%', 'cpuload')])];
      r.unavailable = [{ what: 'Temperatures and voltages', why: 'Not exposed by Windows without admin or vendor tools' }];
      break;
    case 'memory':
      r.facts = [row('Installed', '32.0 GB'), row('In use when checked', '41%', 'memuse'), row('Speed', '4800 MT/s', 'memspeed')];
      r.extra = { totalBytes: 34359738368 };
      r.sections = [kv('Use', [row('Installed', '32.0 GB'), row('Usable by Windows', '31.2 GB', 'memusable'), row('In use', '12.8 GB (41%)', 'memuse'), row('Committed', '18.1 GB of 36.0 GB', 'commit'), row('Slots used', '2 of 4')]),
        tbl('Modules', [col('slot', 'Slot'), col('size', 'Size'), col('type', 'Type'), col('conf', 'Running at (MT/s)', { n: true, c: 'memspeed' }), col('rated', 'Rated (MT/s)', { n: true, c: 'memspeed' }), col('maker', 'Maker'), col('part', 'Part number'), col('serial', 'Serial', { p: true })],
          [{ slot: 'DIMMA2', size: '16.0 GB', type: 'DDR5', conf: 4800, rated: 6000, maker: 'Kingston', part: 'KF560C30-16', serial: '1A2B3C4D' }, { slot: 'DIMMB2', size: '16.0 GB', type: 'DDR5', conf: 4800, rated: 6000, maker: 'Kingston', part: 'KF560C30-16', serial: '5E6F7A8B' }]),
        tbl('Page file', [col('name', 'File'), col('size', 'Size (MB)', { n: true }), col('use', 'In use (MB)', { n: true }), col('peak', 'Peak (MB)', { n: true, c: 'pagepeak' })], [{ name: 'C:\\pagefile.sys', size: 4864, use: 210, peak: 1400 }])];
      r.issues = [iss('info', 'DIMMA2 runs at 4800 MT/s; it is rated 6000 MT/s.', 'Often an XMP/EXPO profile that is off in the BIOS. Leaving it off is the stable choice.', 'memspeed'), iss('info', 'DIMMB2 runs at 4800 MT/s; it is rated 6000 MT/s.', 'Often an XMP/EXPO profile that is off in the BIOS. Leaving it off is the stable choice.', 'memspeed')];
      break;
    case 'storage':
      r.facts = [row('C: free', '41.2 GB (8.8%)', 'freepct'), row('Drives', 2), row('Disk health', 'All healthy', 'diskhealth')];
      r.extra = { drives: [{ drive: 'C:', freePct: 8.8, size: 499e9 }, { drive: 'D:', freePct: 32.9, size: 2e12 }] };
      r.sections = [tbl('Drives', [col('drive', 'Drive'), col('label', 'Label'), col('fs', 'File system'), col('size', 'Size'), col('free', 'Free'), col('freePct', 'Free %', { n: true, c: 'freepct' })],
        [{ drive: 'C:', label: '', fs: 'NTFS', size: '465.1 GB', free: '41.2 GB', freePct: 8.8 }, { drive: 'D:', label: 'Games', fs: 'NTFS', size: '1.82 TB', free: '612.4 GB', freePct: 32.9 }]),
      tbl('Physical disks', [col('name', 'Disk'), col('media', 'Type'), col('bus', 'Bus'), col('size', 'Size'), col('health', 'Health', { c: 'diskhealth' }), col('status', 'Status'), col('serial', 'Serial', { p: true })],
        [{ name: 'Samsung SSD 980 PRO 500GB', media: 'SSD', bus: 'NVMe', size: '465.8 GB', health: 'Healthy', status: 'OK', serial: 'S5GXNF0R123456' }, { name: 'WD_BLACK SN850X 2000GB', media: 'SSD', bus: 'NVMe', size: '1.82 TB', health: 'Healthy', status: 'OK', serial: '23123K800123' }])];
      r.issues = [iss('warning', 'C: is getting full: 8.8% free (41.2 GB).', '', 'freepct')];
      r.unavailable = [{ what: 'Disk wear, temperature and error counts', why: 'Needs admin' }, { what: 'SMART failure prediction', why: 'Needs admin' }];
      break;
    case 'gpu':
      r.facts = [row('Adapter', 'NVIDIA GeForce RTX 4070 SUPER'), row('Driver', '32.0.15.6614 (2024-11-28)'), row('Video memory', '12.0 GB')];
      r.sections = [tbl('Adapters', [col('name', 'Adapter'), col('driver', 'Driver'), col('date', 'Driver date'), col('vram', 'Video memory'), col('mode', 'Display mode'), col('status', 'Status')],
        [{ name: 'NVIDIA GeForce RTX 4070 SUPER', driver: '32.0.15.6614', date: '2024-11-28', vram: '12.0 GB', mode: '2560 x 1440 @ 165 Hz', status: 'OK' }]),
      tbl('Monitors', [col('name', 'Monitor'), col('maker', 'Maker code'), col('year', 'Year', { n: true }), col('serial', 'Serial', { p: true })], [{ name: 'LG ULTRAGEAR', maker: 'GSM', year: 2022, serial: '203NTABC1234' }])];
      r.unavailable = [{ what: 'GPU temperature and clocks', why: 'Not exposed by Windows without vendor tools' }];
      break;
    case 'network':
      r.facts = [row('Connected', 'Ethernet (2.5 Gbps)')];
      r.sections = [tbl('Adapters', [col('name', 'Name'), col('desc', 'Adapter'), col('status', 'Status'), col('speed', 'Link speed', { c: 'linkspeed' }), col('virtual', 'Virtual'), col('ip', 'IPv4', { p: true }), col('gateway', 'Gateway', { p: true }), col('dns', 'DNS', { p: true }), col('mac', 'MAC', { p: true })],
        [{ name: 'Ethernet', desc: 'Realtek Gaming 2.5GbE Family Controller', status: 'Up', speed: '2.5 Gbps', virtual: 'No', ip: '192.168.1.42', gateway: '192.168.1.1', dns: '192.168.1.1', mac: 'D8-BB-C1-12-34-56' },
          { name: 'Wi-Fi', desc: 'MediaTek Wi-Fi 6E MT7922', status: 'Disconnected', speed: '0 bps', virtual: 'No', ip: '', gateway: '', dns: '', mac: '8C-17-59-AB-CD-EF' }])];
      break;
    case 'battery':
      r.facts = [row('Battery', 'None (desktop)')]; r.extra = { present: false };
      break;
    case 'updates':
      r.facts = [row('Last update installed', ago(3).slice(0, 10)), row('Failures (30 days)', 1)];
      r.sections = [tbl('Update history (latest 60)', [col('date', 'When'), col('title', 'Update'), col('op', 'Action'), col('result', 'Result'), col('code', 'Error code')],
        [{ date: ago(3), title: '2024-12 Cumulative Update for Windows 11 Version 24H2 for x64-based Systems (KB5048667)', op: 'Install', result: 'Succeeded', code: '' },
          { date: ago(5), title: 'Security Intelligence Update for Microsoft Defender Antivirus - KB2267602', op: 'Install', result: 'Succeeded', code: '' },
          { date: ago(9), title: 'NVIDIA - Display - 32.0.15.6614', op: 'Install', result: 'Failed', code: '0x80070103' }], { filter: true })];
      r.facts.push(row('Last security update', ago(3).slice(0, 10), 'patchtuesday'));
      r.issues = [iss('warning', '1 update install(s) failed in the last 30 days.', 'Failed: NVIDIA - Display - 32.0.15.6614')];
      break;
    case 'startup':
      r.facts = [row('Start with Windows', '9 on, 3 off', 'startupcount')];
      r.sections = [tbl('Starts with Windows', [col('name', 'Name'), col('enabled', 'On'), col('where', 'From'), col('command', 'Command')],
        ['Steam', 'Discord', 'OneDrive', 'SecurityHealth', 'RtkAudUService', 'Spotify', 'EpicGamesLauncher', 'Logitech G HUB', 'Docker Desktop', 'NZXT CAM', 'Teams', 'Razer Synapse'].map((n, i) => ({ name: n, enabled: i % 4 === 3 ? 'No' : 'Yes', where: i % 2 ? 'You (registry)' : 'All users (registry)', command: `"C:\\Users\\alex\\AppData\\Local\\${n.replace(/\s/g, '')}\\${n.replace(/\s/g, '')}.exe" --silent` })),
      { filter: true, note: 'Read only. To turn one off, use Task Manager > Startup apps.' })];
      r.unavailable = [{ what: 'Tasks of other users and hidden system tasks', why: 'Needs admin' }];
      break;
    case 'services':
      r.facts = [row('Services', '287 total, 121 running'), row('Automatic but stopped', 4, 'svcstopped')];
      r.sections = [tbl('Automatic services that are not running', [col('name', 'Service'), col('svc', 'Name'), col('state', 'State'), col('trigger', 'Trigger start', { c: 'svctrigger' }), col('delayed', 'Delayed'), col('exit', 'Exit code', { n: true, c: 'svcexit' }), col('failed', 'Failed')],
        [{ name: 'Google Update Service (gupdate)', svc: 'gupdate', state: 'Stopped', trigger: 'No', delayed: 'Yes', exit: 0, failed: 'No' }, { name: 'Software Protection', svc: 'sppsvc', state: 'Stopped', trigger: 'Yes', delayed: 'Yes', exit: 0, failed: 'No' },
          { name: 'NZXT CAM Service', svc: 'NZXTCAMService', state: 'Stopped', trigger: 'No', delayed: 'No', exit: 1067, failed: 'Yes', path: '"C:\\Program Files\\NZXT CAM\\resources\\NZXTCAMService.exe"' }, { name: 'Downloaded Maps Manager', svc: 'MapsBroker', state: 'Stopped', trigger: 'Yes', delayed: 'Yes', exit: 0, failed: 'No' }],
        { filter: true, note: 'Trigger-start services stop on their own when idle, which is normal.' })];
      r.issues = [{ ...iss('warning', 'NZXT CAM Service is set to start automatically but stopped with error 1067.', 'Look for the matching error in the event log (Recent errors page).', 'svcexit'), ref: 'service:NZXTCAMService' }];
      break;
    case 'stability':
      r.facts = [row('Last restart', 'Unexpected: blue screen (stop code 0x124)', 'bootcause'), row('Crashes (30 days)', 3, 'crash'), row('Hardware errors', 7, 'whea')];
      r.sections = [kv('Last restart', [row('When', ago(16)), row('Cause', 'Unexpected: blue screen (stop code 0x124)', 'bootcause')]), kv('Last wake from sleep', [row('When', ago(1)), row('Woken by', 'Device -HID-compliant mouse', 'wakesrc')]),
        tbl('Crashes and unexpected restarts', [col('when', 'When'), col('kind', 'What'), col('detail', 'Details')],
          [{ when: ago(16), kind: 'Blue screen', detail: 'The computer has rebooted from a bugcheck. The bugcheck was: 0x00000124 (0x0000000000000000, 0xffffb30ab5a1e028, 0x00000000be000000, 0x00000000800400a5).' },
            { when: ago(16), kind: 'Restart without clean shutdown', detail: 'Stop code 0x124' }, { when: ago(23), kind: 'Restart without clean shutdown', detail: 'No stop code: power loss, hard reset or freeze' }]),
        tbl('Hardware errors (WHEA)', [col('component', 'Component'), col('apic', 'APIC ID', { c: 'apic' }), col('kind', 'Kind'), col('count', 'Count', { n: true }), col('lastS', 'Last')],
          [{ component: 'Processor Core', apic: '6', kind: 'Corrected', count: 6, lastS: ago(2) }, { component: 'Processor Core', apic: '6', kind: 'Fatal', count: 1, lastS: ago(16) }]),
        kv('Crash dumps', [])];
      r.issues = [iss('critical', 'Fatal hardware error: Processor Core, APIC ID 6 (1x).', 'A processor core or cache error on the same APIC ID each time usually means that core is unstable (PBO, Curve Optimizer, undervolt).', 'whea'),
        iss('warning', 'Corrected hardware errors keep happening: Processor Core, APIC ID 6 (6x).', 'Windows fixed them, but repeats often come before crashes.', 'whea')];
      r.unavailable = [{ what: 'powercfg wake details (wake timers, wake-armed devices)', why: 'Needs admin' }, { what: 'Crash dump files', why: 'Needs admin' }];
      break;
    case 'events':
      r.facts = [row('Errors (7 days)', 64), row('Critical', 1), row('Different sources', 9)];
      r.sections = [tbl('Errors by source', [col('level', 'Level'), col('source', 'Source'), col('id', 'Event ID', { n: true }), col('count', 'Count', { n: true }), col('last', 'Last seen'), col('log', 'Log'), col('message', 'Latest message')],
        [{ level: 'Error', source: 'Microsoft-Windows-DistributedCOM', id: 10016, count: 31, last: ago(0.1), log: 'System', message: 'The application-specific permission settings do not grant Local Activation permission for the COM Server application...' },
          { level: 'Error', source: 'Service Control Manager', id: 7034, count: 6, last: ago(1), log: 'System', message: 'The NZXT CAM Service service terminated unexpectedly. It has done this 6 time(s).' },
          { level: 'Error', source: 'Application Error', id: 1000, count: 4, last: ago(2), log: 'Application', message: 'Faulting application name: game.exe, version: 1.0.4.2, faulting module name: nvwgf2umx.dll' },
          { level: 'Critical', source: 'Microsoft-Windows-Kernel-Power', id: 41, count: 1, last: ago(16), log: 'System', message: 'The system has rebooted without cleanly shutting down first.' }], { filter: true, note: 'Critical and Error events from the System and Application logs, last 7 days.' })];
      r.issues = [iss('info', 'Microsoft-Windows-DistributedCOM (event 10016) logged 31 errors in 7 days.', 'Usually harmless noise from Windows itself.')];
      break;
    case 'devices':
      r.facts = [row('Devices with problems', 1, 'devcode')];
      r.sections = [tbl('Devices with problems', [col('name', 'Device'), col('cls', 'Class'), col('code', 'Code', { n: true, c: 'devcode' }), col('what', 'Problem'), col('maker', 'Maker')], [{ name: 'PCI Simple Communications Controller', cls: '', code: 28, what: 'Drivers not installed', maker: '' }])];
      r.issues = [{ ...iss('warning', 'PCI Simple Communications Controller: Drivers not installed (code 28).', 'Device Manager shows the same problem; reinstalling or updating its driver usually fixes it.', 'devcode'), ref: 'device:PCI Simple Communications Controller' }];
      break;
    case 'drivers':
      r.facts = [row('Drivers', '412 (58 from other makers)'), row('Unsigned', 0, 'signed')];
      r.sections = [tbl('Drivers from other makers', [col('name', 'Device'), col('cls', 'Class'), col('provider', 'Provider'), col('version', 'Version'), col('date', 'Date'), col('age', 'Age (years)', { n: true, c: 'drvage' }), col('signed', 'Signed', { c: 'signed' })],
        [{ name: 'NVIDIA GeForce RTX 4070 SUPER', cls: 'DISPLAY', provider: 'NVIDIA', version: '32.0.15.6614', date: '2024-11-28', age: 0, signed: 'Yes' }, { name: 'Realtek Gaming 2.5GbE Family Controller', cls: 'NET', provider: 'Realtek', version: '1125.14.903.2024', date: '2024-09-03', age: 0.3, signed: 'Yes' },
          { name: 'AMD GPIO Controller', cls: 'SYSTEM', provider: 'Advanced Micro Devices, Inc', version: '2.2.0.130', date: '2021-03-02', age: 3.8, signed: 'Yes' }], { filter: true })];
      r.issues = [iss('info', '1 drivers from other makers are over 3 years old.', 'Not a problem on its own; worth a look if that hardware misbehaves.', 'drvage')];
      break;
    case 'apps':
      r.facts = [row('Installed apps', 7), row('Newest', 'Steam (2024-12-01)')];
      r.extra = { owners: [
        { key: 'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{8C4B9F21-7A3E-4D55-9E2C-1B6F0A9D3E77}', name: 'NZXT CAM', publisher: 'NZXT, Inc.', folders: ['c:\\program files\\nzxt cam'], repair: true, uninstall: true },
        { key: 'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Steam', name: 'Steam', publisher: 'Valve Corporation', folders: ['c:\\program files (x86)\\steam'], repair: false, uninstall: true }] };
      r.sections = [tbl('Installed apps', [col('name', 'Name'), col('version', 'Version'), col('publisher', 'Publisher'), col('installed', 'Installed'), col('sizeMB', 'Size (MB)', { n: true, c: 'appsize' }), col('scope', 'For')],
        [['7-Zip 24.08 (x64)', '24.08', 'Igor Pavlov', '2024-08-11', 5.8], ['Discord', '1.0.9173', 'Discord Inc.', '2024-11-20', 92.1], ['Mozilla Firefox (x64 en-US)', '133.0', 'Mozilla', '', 248.3], ['NVIDIA Graphics Driver 566.14', '566.14', 'NVIDIA Corporation', '2024-11-28', null], ['Steam', '2.10.91.91', 'Valve Corporation', '2024-12-01', null], ['Visual Studio Code', '1.95.3', 'Microsoft Corporation', '2024-11-14', 389.2]]
          .map(([name, version, publisher, installed, sizeMB], i) => ({ name, version, publisher, installed, sizeMB, scope: i % 3 ? 'All users' : 'You' })), { filter: true, note: 'From the registry\'s uninstall lists. Store apps are not listed.' })];
      break;
    case 'software': {
      const apps = [['Google Chrome', 'Google.Chrome', '131.0.6778.86', '131.0.6778.140', 'winget'], ['Mozilla Firefox (x64 en-US)', 'Mozilla.Firefox', '133.0', '133.0.3', 'winget'], ['7-Zip 24.08 (x64)', 'Ip.7-Zip', '24.08', '24.09', 'winget'],
        ['Discord', 'Discord.Discord', '1.0.9173', '1.0.9175', 'winget'], ['Visual Studio Code', 'Microsoft.VisualStudioCode', '1.95.3', '1.96.0', 'winget'], ['VLC media player', 'VideoLAN.VLC', '3.0.20', '3.0.21', 'winget'], ['Zoom Workplace', 'Zoom.Zoom', '6.2.11', '6.3.0', 'winget']]
        .map(([name, id, installed, available, source]) => ({ name, id, installed, available, source, cmd: `winget upgrade --id ${id} --exact --source ${source}` }));
      r.extra = { method: 'WinGet PowerShell module', apps, hidden: 4 };
      r.facts = [row('Apps with updates', apps.length, 'swupdates'), row('Hidden by your ignores and pins', 4, 'pins'), row('Checked with', 'WinGet PowerShell module')];
      apps.forEach((a) => { a.kev = ''; });
      apps[0].kev = 'CVE-2026-11742 (+1)'; apps[2].kev = 'CVE-2026-9134';
      r.facts.push(row('Known exploited (CISA)', 2, 'kev'));
      r.issues = [
        { sev: 'critical', check: 'software', c: 'kev', text: 'Google Chrome is out of date and CISA lists 2 actively exploited vulnerabilities in it (CVE-2026-11742, added 2026-12-02).', hint: 'Update it now (131.0.6778.86 -> 131.0.6778.140). Possible exposure: SystemDash matches by name and cannot see which versions each CVE affects. Google Chromium V8 contains a type confusion vulnerability that allows a remote attacker to execute code via a crafted HTML page.', link: 'https://www.cisa.gov/known-exploited-vulnerabilities-catalog?search_api_fulltext=CVE-2026-11742', linkText: 'CISA', cve: 'CVE-2026-11742', product: 'Google Chrome', version: '131.0.6778.86' },
        { sev: 'critical', check: 'software', c: 'kev', text: '7-Zip 24.08 (x64) is out of date and CISA lists 1 actively exploited vulnerability in it (CVE-2026-9134, added 2026-11-18).', hint: 'Update it now (24.08 -> 24.09). Possible exposure: SystemDash matches by name and cannot see which versions each CVE affects.', link: 'https://www.cisa.gov/known-exploited-vulnerabilities-catalog?search_api_fulltext=CVE-2026-9134', linkText: 'CISA', cve: 'CVE-2026-9134', product: '7-Zip 24.08 (x64)', version: '24.08' },
        iss('warning', `${apps.length} apps have updates.`, 'Including Google Chrome, Mozilla Firefox (x64 en-US), 7-Zip 24.08 (x64). Update them with UniGetUI or WinGet.', 'swupdates')];
      r.extra.kevCount = 1240;
      r.sections = [tbl('Apps with updates', [col('name', 'App'), col('installed', 'Installed'), col('available', 'Available'), col('kev', 'Known exploited', { c: 'kev' }), col('source', 'Source', { copy: 'cmd' }), col('id', 'WinGet id')], apps, { filter: true, note: 'Read only: SystemDash never installs anything. Click a source to copy the winget command for that app, then paste it in a terminal; or use UniGetUI. Apps you pinned in WinGet or ignored in UniGetUI are left out.' })];
      break;
    }
    default: break;
  }
  r.ms = 120 + Math.round(Math.random() * 900);
  r.at = new Date().toISOString();
  return r;
}

function issuesTotal() {
  const n = { critical: 0, warning: 0, info: 0 };
  saved.forEach((r) => r.issues.forEach((i) => { n[i.sev]++; }));
  return n;
}
const snap = () => ({ mode: 'standalone', version: '0.1.0', theme: '', glass: false, frost: 0.6, launcherVersion: '', halted, error: null, settings, issues: issuesTotal(), running: !!running, traffic });

function deliver(id, cached) {
  const body = saved.get(id);
  emit('data', { key: `check:${id}`, ok: true, cached, at: body.at, body: JSON.parse(JSON.stringify(body)) });
}
function runOne(id) {
  const body = build(id);
  saved.set(id, body);
  const len = JSON.stringify(body).length;
  const src = CHECKS.find((c) => c[0] === id)[2];
  traffic.requests++; traffic.bytes += len;
  (traffic.byHost[src] ||= { requests: 0, bytes: 0, errors: 0 }).requests++; traffic.byHost[src].bytes += len;
  (traffic.byKind[id] ||= { requests: 0, bytes: 0 }).requests++; traffic.byKind[id].bytes += len;
  traffic.last.unshift({ at: new Date().toISOString(), key: `check:${id}`, host: src, bytes: len, ms: body.ms, ok: true }); traffic.last.length = Math.min(40, traffic.last.length);
  deliver(id, false);
}
function startRun(ids) {
  const list = ids && ids.length ? ids : CHECKS.filter((c) => !c[3]).map((c) => c[0]);
  running = { list, i: 0, t0: Date.now() };
  const step = () => {
    if (!running || halted) return;
    const r = running;
    if (r.i >= r.list.length) {
      const n = issuesTotal();
      emit('sync', { running: false, pct: 100, exitCode: 0, summary: `${r.list.length} checks in ${Math.round((Date.now() - r.t0) / 1000)} s - ${n.critical} critical, ${n.warning} warnings`, lastRun: new Date().toISOString(), issues: n });
      running = null; return;
    }
    const id = r.list[r.i];
    emit('sync', { running: true, pct: Math.round((100 * r.i) / r.list.length), text: `Checking ${CHECKS.find((c) => c[0] === id)[1]} (${r.i + 1} of ${r.list.length})` });
    setTimeout(() => { if (running !== r || halted) return; runOne(id); r.i++; step(); }, 250 + Math.random() * 450);
  };
  step();
}

// live readings: a gentle random walk
const lv = { cpu: 12, perf: 104, mem: 13.4, dr: 2e6, dw: 1e6, nr: 5e5, nt: 6e4, gpu: 8 };
const walk = (v, lo, hi, s) => Math.max(lo, Math.min(hi, v + (Math.random() - 0.5) * s));
function liveTick() {
  clearTimeout(liveTimer);
  if (sensorsWanted && !halted && settings.liveOn) sensorTick();
  if (!liveWanted || halted || !settings.liveOn) { liveTimer = setTimeout(liveTick, sensorsWanted ? settings.liveSeconds * 1000 : 500); return; }
  lv.cpu = walk(lv.cpu, 1, 100, 16); lv.perf = walk(lv.perf, 60, 125, 10); lv.mem = walk(lv.mem, 10, 20, 0.6); lv.dr = walk(lv.dr, 0, 2e8, 1e7); lv.dw = walk(lv.dw, 0, 1e8, 6e6); lv.nr = walk(lv.nr, 0, 3e7, 2e6); lv.nt = walk(lv.nt, 0, 5e6, 2e5); lv.gpu = walk(lv.gpu, 0, 100, 12);
  traffic.samples++;
  emit('live', { at: new Date().toISOString(), cpu: Math.round(lv.cpu), cores: Array.from({ length: 16 }, () => Math.round(walk(lv.cpu, 0, 100, 40))), perfPct: Math.round(lv.perf), memTotal: 33.4e9, memUsed: lv.mem * 1e9, diskR: lv.dr, diskW: lv.dw, diskBusy: Math.round(Math.min(100, lv.dr / 2e6)), netRx: lv.nr, netTx: lv.nt, gpu: Math.round(lv.gpu) });
  liveTimer = setTimeout(liveTick, settings.liveSeconds * 1000);
}

if (!q.has('empty')) CHECKS.forEach(([id, , , online]) => { if (!online || !q.has('unchecked')) saved.set(id, build(id)); });

export async function request(cmd, args) {
  await new Promise((r) => setTimeout(r, 30));
  if (/^(analyst|remediation|playbook|cve)\./.test(cmd)) return analystRequest(cmd, args || {}, emit, { halted });
  switch (cmd) {
    case 'init': {
      const s = snap();
      if (q.has('glass')) { s.mode = 'launcher'; s.theme = settings.theme; s.glass = true; s.frost = Number(q.get('frost') ?? 0.6); }
      return { ...s, updateNote: null, checks: CHECKS.map(([id, title, source, online]) => ({ id, title, source, online: !!online, saved: saved.has(id) })), limits: {}, analyst: analystInit() };
    }
    case 'data.get': {
      const id = String(args.key).slice(6);
      if (!CHECKS.some((c) => c[0] === id)) throw new Error('unknown data key');
      if (halted && !args.cacheOnly && args.force) throw new Error('Diagnostics are paused.');
      if (args.force && !args.cacheOnly) { setTimeout(() => runOne(id), 400); return 'queued'; }
      if (saved.has(id)) { setTimeout(() => deliver(id, true), 10); return 'cached'; }
      return 'missing';
    }
    case 'live.want': liveWanted = !!args.on; if (args.sensors && !sensorsWanted) namesSent = false; sensorsWanted = !!args.sensors; if (sensorsWanted) namesSent = false; liveTick(); return true;
    case 'sensors.alerts': return true;
    case 'settings.set': settings[args.key] = args.value; if (args.key === 'autoRun' && args.value) settings.autoAck = true; liveTick(); return snap();
    case 'sync.run': if (halted) throw new Error('Diagnostics are paused. Resume first.'); if (running) return { started: false, busy: true }; startRun(args.ids); return { started: true, checks: (args.ids || CHECKS).length };
    case 'sync.cancel': if (running) { running = null; emit('sync', { running: false, pct: 0, cancelled: true }); } return true;
    case 'traffic.get': return { uptimeSec: Math.round(performance.now() / 1000), ...traffic, wireBytes: traffic.bytes, liveOn: liveWanted && !halted, lastList: traffic.last, last: traffic.last[0] ? `${traffic.last[0].key}` : '' };
    case 'cache.clear': saved.clear(); return true;
    case 'report.save': return { path: `C:\\Users\\you\\AppData\\Local\\SystemDash\\reports\\SystemDash-report-preview.${args.format}`, name: `SystemDash-report-preview.${args.format}`, folder: 'C:\\Users\\you\\AppData\\Local\\SystemDash\\reports', size: String(args.content || '').length };
    case 'report.folder': return true;
    case 'open.url': window.open(args.url, '_blank', 'noopener'); return true;
    case 'open.windows': return true;
    case 'app.plan': return { name: 'NZXT CAM', command: args.action === 'repair' ? 'msiexec.exe /fa {8C4B9F21-7A3E-4D55-9E2C-1B6F0A9D3E77}' : 'MsiExec.exe /X{8C4B9F21-7A3E-4D55-9E2C-1B6F0A9D3E77}' };
    case 'app.run': if (halted) throw new Error('SystemDash is paused. Resume first.'); return { started: true, name: 'NZXT CAM' };
    case 'traffic.stop': halted = true; if (running) { running = null; emit('sync', { running: false, pct: 0, cancelled: true }); } emit('traffic', { stopped: true }); return snap();
    case 'traffic.resume': halted = false; emit('traffic', { stopped: false }); liveTick(); return snap();
    case 'update.check': setTimeout(() => emit('update', { running: false, action: 'Check', result: { status: 'current', latest: '0.1.0' } }), 600); return true;
    case 'update.stage': case 'update.cancel': case 'update.apply': return true;
    default: throw new Error(`unknown command: ${cmd}`);
  }
}
