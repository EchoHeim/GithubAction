@echo off
rem One-shot deploy wrapper. Runs setup.ps1 with -ExecutionPolicy Bypass
rem because this repo lives on a UNC share and the default policy blocks it.
rem
rem Usage:
rem   setup.cmd -DryRun                 :: pack only, no account needed
rem   setup.cmd -AutoLogin              :: login in browser, then deploy
rem   setup.cmd -Token github_pat_xxx   :: deploy with an explicit PAT
setlocal
set "PS=pwsh"
where pwsh >nul 2>nul || set "PS=powershell"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" pause
exit /b %RC%
