@echo off
chcp 65001 >nul
title WUO - Maximum Performance
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -Command "Start-Process '%~f0' -Verb RunAs" 2>nul
    if %errorlevel% neq 0 (
        echo [ERROR] Right-click this file and choose "Run as administrator".
        pause
    )
    exit /b 0
)
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Apply-MaxPerformance.ps1"
echo.
pause
