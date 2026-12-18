# SystemDash

A diagnostics report for your own PC: a DashLauncher tab (id `sysdash`) that also runs on its own with
`Start-SystemDash.bat`.

- **Local, unless you press a button.** Reads this PC: CIM/WMI, performance counters, the System and Application event
  logs, the registry, Windows Update history. Online only when asked: the update check (GitHub), Check for updates
  (WinGet and CISA), Verify exposure (NVD), and the optional Analyst (Anthropic API, see below).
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

## Analyst (optional AI agent)

Off by default. When you turn it on (Settings > Analyst, with your own Anthropic API key) it reads what SystemDash
shows, asks the PC follow-up questions through a read-only tool set, works out causes, and proposes what to do:

- **Diagnose** on any issue, a **Health review** of everything, or a question in your own words.
- **Findings** with the evidence (event ids and counts, values, versions) and a status: Open, Remediation pending,
  Remediated, Verified, Recurred, Dismissed.
- **Runbooks**: manual steps with commands to copy. Anything that needs admin is always a Runbook; SystemDash never
  elevates.
- **Remediate**: a playbook from the library, run as you only after you confirm the plan. Each one records the
  evidence before and after, re-runs the related checks, can be **Verified again** after a 24-hour watch window, and
  can be **Rolled back**. The Analyst may draft new playbooks; they run only after you review the scripts and
  **Approve to library** (pinned by SHA-256, so an edited script stops working until approved again).
- **Verify exposure** (works without the Analyst too): checks a CISA-flagged app's installed version against the
  affected version ranges NVD publishes, and says Confirmed exposure, Not exposed (patched) or Inconclusive.

It is the only part of SystemDash, and the only dash, that sends data about the PC off the PC: names, addresses,
serial numbers and keys are removed first, every request shows in the traffic panel, and the pause switch and
DashLauncher's stop button abort it mid-request. The key is kept with Windows DPAPI for your account on this PC only.

**Kill switch.** Settings > Analyst > **Disable Analyst** (or `tools\Disable-SystemDashAnalyst.bat` if SystemDash
will not open) stops it at once and keeps its AI code from loading again until you re-enable it; SystemDash is then
the plain dashboard. **Roll back all remediations** undoes every change it made, newest first, and works with the
Analyst disabled. The last resort is SystemDash v0.4.0, the version before Analyst. See `docs\ANALYST.md`.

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
- `modules\SysDash.Analyst.ps1` and `SysDash.Analyst.Agent.ps1`: the Analyst (loaded only when present and not disabled).
- `modules\SysDash.Playbooks.ps1`: the remediation library and engine. `modules\SysDash.Cve.ps1`: Verify exposure.
  Neither is AI, and both keep working with the Analyst disabled.
- Analyst data: `%LOCALAPPDATA%\SystemDash\analyst` (key, sessions, plans, records, drafts, quarantine).
- `tools\Test-SdChecks.ps1`: runs the checks without the window and prints what each found and how long it took.
- `ui\`: the page. `ui\dev\mock.js` lets it run in a browser against a made-up PC (serve `ui` and open `index.html`).

Started from DashLauncher's Sample dash; NBADash is the reference for the look and the navigation bar.
