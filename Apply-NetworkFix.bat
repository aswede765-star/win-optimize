@echo off
chcp 65001 >nul
title WUO - Network Fix
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting administrator privileges...
    powershell -Command "Start-Process '%~f0' -Verb RunAs" 2>nul
    if %errorlevel% neq 0 (
        echo [ERROR] Cannot elevate. Right-click this file and choose "Run as administrator".
        pause
    )
    exit /b 0
)
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Apply-NetworkFix.ps1"
echo.
pause
