@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0multi_host.ps1" %*
exit /b %ERRORLEVEL%
