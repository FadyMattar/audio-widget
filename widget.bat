@echo off
rem Opens the widget without building the exe (slower start).
start "" powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0AudioWidget.ps1" -Action gui
