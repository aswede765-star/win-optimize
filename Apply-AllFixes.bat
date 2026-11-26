@echo off
chcp 65001 >nul
title WUO - All Fixes
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting administrator privileges...
    powershell -Command "Start-Process '%~f0' -Verb RunAs" 2>nul
    if %errorlevel% neq 0 (
        echo [ERROR] Right-click this file and choose "Run as administrator".
        pause
    )
    exit /b 0
)
cd /d "%~dp0"

echo.
echo ===== 1/2: remove infection =====
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Remove-Infection.ps1"

echo.
echo ===== 2/2: DNS and WU cache =====
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Apply-NetworkFix.ps1"

echo.
echo ===== DONE =====
pause
