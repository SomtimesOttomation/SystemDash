# SystemDash Analyst

The optional AI agent in SystemDash. This is the reference for how it works, what it may do, and how to turn it off
and undo everything it did.

## The loop

1. **Observe.** It starts from what the dashboard shows (every open issue) and digs in with read-only tools:
   `get_check`, `query_events` (System and Application logs), `run_query` (an allowlist of read-only PowerShell
   commands, checked with the PowerShell parser before it runs; 20 s limit) and `rerun_check`.
2. **Diagnose.** It links related symptoms into one cause where the evidence supports it, and says how sure it is.
3. **Propose.** For each finding: a remediation from the playbook library, a Runbook, or nothing.
4. **Act, only when you press Remediate.** The plan shows the steps, the risk and whether it can be rolled back.
5. **Verify.** Evidence before and after, the related checks re-run, then Verify again after the 24-hour watch window.
6. **Report.** Each remediation leaves a record: cause, change, evidence, checks before and after, rollback data.

Proactive: Health review (a button, or opt-in after every diagnostics run). Reactive: Diagnose on any issue, or a
question.

## What it can never do

- Run anything as admin, or ask Windows to elevate. Admin work is always a Runbook for you to do.
- Change the PC without your confirmation. The AI only writes plans; the remediation engine
  (`SysDash.Playbooks.ps1`, not AI) runs them.
- Run a playbook you have not approved. Built-in playbooks ship with SystemDash; drafts from the Analyst run only
  after you review the scripts and press Approve to library. Approved scripts are pinned by SHA-256.
- Send identifiers. Before anything goes to the API: user profile path, computer, user and domain names, IP and MAC
  addresses, e-mail addresses, product keys and API keys are replaced, and values SystemDash marks as identifying
  are hidden.

## Built-in playbooks

| Playbook | What it changes | Undo |
|---|---|---|
| Turn off Game Bar background capture | HKCU GameDVR AppCaptureEnabled and GameConfigStore GameDVR_Enabled to 0 | Restores the old values |
| Stop an app starting with Windows | Marks one HKCU startup item Disabled (StartupApproved), like Task Manager | Restores the old value |
| Clear old temporary files | Moves old %TEMP% files to a quarantine, emptied after 7 days | Moves them back (within 7 days) |
| Restart Windows Explorer | Restarts explorer.exe | Nothing to undo |

## Kill switch, three levels

1. **Disable Analyst** (Settings > Analyst, or `tools\Disable-SystemDashAnalyst.bat`): stops the request in flight,
   sends nothing more, and writes `%LOCALAPPDATA%\SystemDash\analyst.disabled`. While that file exists the AI code
   (`SysDash.Analyst*.ps1`) is not loaded at all, the Analyst page, Diagnose buttons and navigation link disappear,
   and SystemDash is the plain dashboard. Re-enable from the same place (then restart SystemDash).
2. **Roll back all remediations**: undoes every change the remediations made, newest first, using the records.
   Works with the Analyst disabled.
3. **Back to v0.4.0**: drop `SystemDash-v0.4.0.zip` into `DashLauncher\updates` (or replace the
   `modules\SystemDash` folder with it). The repo keeps that state on the branch `housekeeping/baseline-pre-analyst`.
   Roll back first: removing the code does not undo changes already made.

## Files

| Where | What |
|---|---|
| `%LOCALAPPDATA%\SystemDash\analyst\key.dat` | The API key, DPAPI-encrypted for your Windows account |
| `...\analyst\sessions` | Questions and reviews (newest 40) |
| `...\analyst\plans`, `records`, `drafts`, `playbooks`, `quarantine` | Remediation plans, records, draft and approved playbooks, moved temp files |
| `%APPDATA%\SystemDash\approved-playbooks.json` | SHA-256 of each playbook you approved |
| `%LOCALAPPDATA%\SystemDash\cache\cve-verdicts.json`, `cache\nvd` | Verify exposure verdicts and NVD answers (24 h) |
