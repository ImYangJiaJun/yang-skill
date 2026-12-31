@echo off
setlocal
set "CS_ARGS=%* "
set "CS_ARGS=%CS_ARGS:--key - =--key=- %"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0card_state.ps1" %CS_ARGS%
exit /b %ERRORLEVEL%
