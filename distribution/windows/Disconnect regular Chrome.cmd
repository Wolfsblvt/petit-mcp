@echo off
cd /d "%~dp0"
echo Remove the Dear Little Planet Collector from chrome://extensions first.
echo Press Ctrl+C to cancel or any key when it has been removed.
pause >nul
"Runtime\python.exe" companion.py chrome-disconnect
set "connection_exit=%ERRORLEVEL%"
pause
exit /b %connection_exit%
