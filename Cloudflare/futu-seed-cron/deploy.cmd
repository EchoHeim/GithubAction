@echo off
rem Wrapper: this repo lives on a UNC share (\\fs.local\...), and scripts run from
rem a network path are blocked by the default execution policy. This calls
rem deploy.ps1 with -ExecutionPolicy Bypass.
rem
rem Usage:
rem   deploy.cmd -DryRun
rem   deploy.cmd -Token github_pat_xxx -TriggerKey my-key
setlocal
set "PS=pwsh"
where pwsh >nul 2>nul || set "PS=powershell"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy.ps1" %*
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" pause
exit /b %RC%
