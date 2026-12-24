@echo off
setlocal
set "NS_ARGS=%* "
set "NS_ARGS=%NS_ARGS:--records - =--records=- %"
set "NS_ARGS=%NS_ARGS:--json - =--json=- %"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0notify_state.ps1" %NS_ARGS%
exit /b %ERRORLEVEL%
