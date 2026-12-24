@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0validate-skills.ps1" %*
exit /b %ERRORLEVEL%
