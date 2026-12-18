@echo off
setlocal
if exist "%~dp0AstroHybridVRLauncher.exe" (
  start "" "%~dp0AstroHybridVRLauncher.exe"
  exit /b 0
)
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0AstroHybrid VR Launcher.ps1"
if errorlevel 1 pause