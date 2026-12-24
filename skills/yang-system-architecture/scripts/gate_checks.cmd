@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0gate_checks.ps1" %*
exit /b %ERRORLEVEL%
