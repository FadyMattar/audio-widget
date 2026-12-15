@echo off
rem Disconnects your Bluetooth headphones.
rem Auto-detects the device. To pick one: disconnect.bat "part of its name"
if "%~1"=="" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action disconnect
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action disconnect -Name "%~1"
)
