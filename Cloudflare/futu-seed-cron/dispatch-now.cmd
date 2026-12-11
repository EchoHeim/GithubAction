@echo off
rem Wrapper for dispatch-now.ps1 (scripts on a UNC share are blocked by the
rem default execution policy the same way, so bypass it here).
rem
rem Usage:
rem   set GH_TOKEN=github_pat_xxx
rem   dispatch-now.cmd
rem   dispatch-now.cmd -Token github_pat_xxx
setlocal
set "PS=pwsh"
where pwsh >nul 2>nul || set "PS=powershell"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0dispatch-now.ps1" %*
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" pause
exit /b %RC%
