# Changelog

Changes are grouped by label: Feature, Bug/Fix, Redesign, Housekeeping. Every merged change lands under Unreleased first and moves to a version heading when that release is published.

Release rhythm: changes are merged as they are done without changing VERSION, and released in batches on Mondays and Thursdays. Real user-facing bugs can be released right away.

## Unreleased

_Nothing yet._

## Released

### v0.2.0

**Feature**
- Health seat map at the top of the overview: one seat per thing tested, Healthy (green), Warning (yellow) or Critical (red), like a parliament seat chart. Hover a seat to see what it is; click it to open its page.

### v0.1.0

**Feature**
- First version: a read-only diagnostics report of this PC, with no admin rights needed. 15 checks: Windows, CPU, memory, storage, graphics, network, battery, Windows Update, startup apps, services, stability, recent errors, devices, drivers and installed apps.
- Overview with a health summary (issues by severity) and a card per page; detail pages with sortable, filterable tables.
- Live CPU, memory, disk, network and GPU counters while the tab is visible and the page shows them.
- Stability page: why the last restart happened, last wake source, blue screens, unexpected restarts, and hardware (WHEA) errors grouped by component and APIC ID.
- Export to HTML or JSON, with identifiers hidden by default.
- Issues found show as the launcher's badge; runs show on the launcher's progress ring.

**Housekeeping**
- Started from DashLauncher's Sample dash (v0.16.0), renamed to SystemDash (id `sysdash`).
