@echo off
rem Turns the hands-free (mic) profile ON. Connecting gets slower while it is on. Needs btcom.
rem Auto-detects the device. To pick one: mic-on.bat "part of its name"
if "%~1"=="" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action mic-on
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action mic-on -Name "%~1"
)
pause
