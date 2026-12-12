@echo off
setlocal
"%~dp0Runtime\python.exe" "%~dp0companion.py" share
set "share_exit=%ERRORLEVEL%"
pause
exit /b %share_exit%
