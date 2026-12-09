# SystemDash

A diagnostics report for your own PC: a DashLauncher tab (id `sysdash`) that also runs on its own with
`Start-SystemDash.bat`.

- **Local only.** Reads this PC: CIM/WMI, performance counters, the System and Application event logs, the registry,
  Windows Update history. The only thing that goes online is the update check (GitHub).
- **No admin.** Runs as a normal user. Anything Windows only shows to administrators (disk wear and SMART, TPM,
  powercfg wake details, crash dump folders, the Security log) is shown as "Needs admin" and skipped. It never asks to
  elevate.
- **Read-only, with one exception you start yourself.** It reports and never changes, stops or "fixes" anything on its
  own. The exception: when a service or device problem belongs to an installed app, the issue offers **Repair...** and
  **Uninstall...** for that app. Each one shows the exact command in a confirm dialog every time, runs the app's own
  installer in its own window, never elevates (Windows asks if the uninstaller needs admin), is disabled while paused,
  and is logged in the traffic panel.
- **Private.** Never reads product keys or passwords. Exports hide identifiers (computer and user name, serial numbers,
  network and MAC addresses) unless you tick "include identifiers".

## What it checks

| Page | Checks |
| --- | --- |
| Overview | Health summary (issues by severity) and a card per page, with live CPU, memory, disk, network and GPU |
| CPU, Memory, Storage, Graphics, Network | Hardware details, plus live counters while the page is open |
| Battery | Charge and wear (laptops) |
| Windows & updates | Edition, build, uptime, BIOS, Secure Boot, activation state, pending restart, Windows Update history |
| Startup & services | Startup apps and log-on tasks, automatic services that stopped with an error |
| Stability | Why the last restart happened, last wake source, blue screens, unexpected restarts, WHEA hardware errors (by component and APIC ID), display driver timeouts |
| Recent errors | Critical and Error events from the last 7 days, grouped by source |
| Devices & drivers | Device Manager problem codes, unsigned and old drivers |
| Installed apps | From the registry's uninstall lists |
| Sensors | A gamer-style sensor panel from HWiNFO: dials, core map, temperature graph, fans, board, power, with your own widgets and limits (Edit panel) |

Run diagnostics on the overview (or F5) runs every check, one at a time (about 10 to 40 seconds). Re-check on a page
runs only that page's checks. Automatic re-runs are off by default and opt-in, behind a warning. The status button in
the navigation bar (and DashLauncher's stop button) pauses runs and live counters until you resume.

## Sensors (HWiNFO)

The Sensors page shows what HWiNFO64 measures. HWiNFO must be running and sharing its sensors:

- **Shared Memory Support** (HWiNFO Settings): every sensor. The free HWiNFO switches it off after 12 hours; tick it again.
- or **HWiNFO Gadget** (sensor window > Settings > HWiNFO Gadget, "Report value in Gadget"): only the ticked sensors.

Sensors are read only while the Sensors page is open, at the live interval, and stop when paused, hidden or stopped by
DashLauncher. SystemDash never changes fans, clocks or voltages.

## Files and data

- Settings: `%APPDATA%\SystemDash`. Saved results, reports and the WebView2 profile: `%LOCALAPPDATA%\SystemDash`.
  Nothing is kept in the dash's own folder, so updates never wipe it, and reports never go into the repo or a release zip.
- `modules\SystemDash.Host.psm1`: the dash contract backend (worker runspace for checks, a small one for live counters).
- `modules\SysDash.Checks.ps1`: the checks themselves.
- `tools\Test-SdChecks.ps1`: runs the checks without the window and prints what each found and how long it took.
- `ui\`: the page. `ui\dev\mock.js` lets it run in a browser against a made-up PC (serve `ui` and open `index.html`).

Started from DashLauncher's Sample dash; NBADash is the reference for the look and the navigation bar.
