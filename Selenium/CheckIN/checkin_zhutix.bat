@echo off
REM ============================================================
REM  Zhutix daily check-in (local runner)
REM
REM  Why this exists (2026-11-29):
REM    GitHub runner egress IP always gets HTTP 502 from zhutix
REM    (nginx upstream failure, request never reaches WordPress).
REM    Forced IPv4 + 3 retries did not help. The same token works
REM    instantly from this machine, so it is the egress path being
REM    blocked, not the credentials. Same story as JoinQuant.
REM
REM  Run: double-click this file, or point Task Scheduler at it.
REM  Credentials live in .env.local next to this file (gitignored).
REM
REM  Task Scheduler hint: daily at 07:30, tick
REM  "Run task as soon as possible after a scheduled start is missed"
REM  -- a sleeping PC will not catch up otherwise.
REM
REM  NOTE: keep this file pure ASCII. cmd.exe decodes .bat as GBK
REM  here, and UTF-8 Chinese comments break the line structure.
REM ============================================================

setlocal
set "REPO=%~dp0..\.."
set "PY=C:\Users\Lodge\.workbuddy\binaries\python\envs\checkin\Scripts\python.exe"

if not exist "%PY%" (
    echo [X] Python venv not found: %PY%
    exit /b 1
)

cd /d "%REPO%"
"%PY%" -B "Selenium\CheckIN\run_local.py" zhutix
exit /b %ERRORLEVEL%
