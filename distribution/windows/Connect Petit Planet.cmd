@echo off
setlocal
"%~dp0Runtime\python.exe" "%~dp0companion.py" connect
set "connection_exit=%ERRORLEVEL%"
pause
exit /b %connection_exit%
