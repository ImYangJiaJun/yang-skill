@echo off
setlocal
set "RC_ARGS=%* "
set "RC_ARGS=%RC_ARGS:--input - =--input=- %"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0render_card.ps1" %RC_ARGS%
exit /b %ERRORLEVEL%
