@echo off
rem Turns the hands-free (mic) profile OFF for fast connects. Needs btcom.
rem Auto-detects the device. To pick one: mic-off.bat "part of its name"
if "%~1"=="" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action mic-off
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action mic-off -Name "%~1"
)
pause
