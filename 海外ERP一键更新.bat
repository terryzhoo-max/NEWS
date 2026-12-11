@echo off
rem AlphaCore overseas ERP monthly one-click update launcher
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0overseas_erp_update.ps1"
if errorlevel 1 pause
