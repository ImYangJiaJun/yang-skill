@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0multi_host_hook.ps1"
exit /b 0
