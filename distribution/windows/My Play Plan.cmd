@echo off
setlocal
"%~dp0Runtime\python.exe" "%~dp0companion.py" plan
set "plan_exit=%ERRORLEVEL%"
pause
exit /b %plan_exit%
