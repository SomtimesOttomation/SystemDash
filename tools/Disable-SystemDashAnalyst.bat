@echo off
rem SystemDash Analyst kill switch, for when the dash will not open.
rem   Disable-SystemDashAnalyst.bat         turn the Analyst off (its AI code is not loaded at all)
rem   Disable-SystemDashAnalyst.bat enable  allow it again
rem Restart SystemDash (or Restart and Reload in DashLauncher) afterwards.
setlocal
set "F=%LOCALAPPDATA%\SystemDash\analyst.disabled"
if /i "%~1"=="enable" (
  del "%F%" 2>nul
  echo Analyst can load again. Restart SystemDash, then turn it on in Settings ^> Analyst.
  goto :eof
)
if not exist "%LOCALAPPDATA%\SystemDash" mkdir "%LOCALAPPDATA%\SystemDash"
echo Analyst disabled %date% %time% with tools\Disable-SystemDashAnalyst.bat> "%F%"
echo Analyst disabled. SystemDash will not load the AI code or send anything to Anthropic.
echo To undo the changes it made, open Settings ^> Analyst ^> Roll back all remediations.
echo Restart SystemDash now.
