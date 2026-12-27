@echo off
if not exist "%~dp0scripts\common.ps1" (
  echo.
  echo   Right-click the zip, choose "Extract All", and open this from the folder that makes.
  echo.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\3-install.ps1"
