@echo off
chcp 65001 >nul
title IT-Tools Live-ISO Builder
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0ISO-bauen.ps1"
echo.
pause
