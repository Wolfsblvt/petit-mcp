@echo off
setlocal
"%~dp0Runtime\python.exe" "%~dp0companion.py" plan --choose-planet --interactive
set "plan_exit=%ERRORLEVEL%"
if not "%plan_exit%"=="0" pause
exit /b %plan_exit%
