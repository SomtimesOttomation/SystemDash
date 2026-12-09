# SystemDash

A system diagnostics report for your own PC, as a DashLauncher tab or on its own window. It reads the local machine
only (CIM/WMI, performance counters, event logs, the registry), needs no admin rights and never changes anything.

Work in progress: started from DashLauncher's Sample dash. Run it with `Start-SystemDash.bat`.

Settings live in `%APPDATA%\SystemDash`; cache, reports and the WebView2 profile in `%LOCALAPPDATA%\SystemDash`.
Reports can hold identifying details about your PC, so they never go into this repo or a release zip.
