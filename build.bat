@echo off
rem Builds "Audio Widget.exe" (run again after changing AudioWidget.ps1).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build.ps1"
pause
