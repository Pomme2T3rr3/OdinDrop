@echo off
rem Lance l'interface Odin ROM Manager (double-clic).
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0scripts\odin-rom-manager.ps1"
