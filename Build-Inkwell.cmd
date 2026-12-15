@echo off
setlocal
cd /d "%~dp0"
where py >nul 2>nul
if errorlevel 1 goto python
py -3 tools\build-and-publish.py %*
goto done
:python
python tools\build-and-publish.py %*
:done
if errorlevel 1 (
  echo.
  echo Build or publication stopped. See the message above.
  pause
  exit /b 1
)
exit /b 0
