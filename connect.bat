@echo off
rem Connects your Bluetooth headphones instantly and makes them the default output.
rem Auto-detects the device. To pick one: connect.bat "part of its name"
if "%~1"=="" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action connect
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action connect -Name "%~1"
)
