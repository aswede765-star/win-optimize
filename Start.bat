@echo off
setlocal
chcp 65001 >nul
title Windows Ultimate Optimizer
color 0A

:: Проверка наличия PowerShell
where powershell >nul 2>nul
if %errorlevel% neq 0 (
    echo [ОШИБКА] PowerShell не найден в системе!
    echo Установите PowerShell 5.1 или выше.
    pause
    exit /b 1
)

:: Проверка прав администратора
net session >nul 2>&1
if %errorlevel% neq 0 (
    if "%~1"=="noadmin" (
        echo.
        echo [ВНИМАНИЕ] Запуск без прав администратора.
        echo Некоторые функции будут недоступны.
        echo.
        timeout /t 3 /nobreak >nul
        goto :RUN
    )
    
    echo [INFO] Требуются права администратора. Запрашиваю повышение...
    powershell -Command "Start-Process '%~f0' -ArgumentList 'noadmin' -Verb RunAs" 2>nul
    
    if %errorlevel% neq 0 (
        echo [ОШИБКА] Не удалось запросить права администратора.
        echo Запускаю в ограниченном режиме...
        timeout /t 3 /nobreak >nul
        goto :RUN
    )
    exit /b 0
)

:RUN
cd /d "%~dp0"
powershell -ExecutionPolicy Bypass -File "Optimizer.ps1"

if %errorlevel% neq 0 (
    echo.
    echo [ОШИБКА] Скрипт завершился с ошибкой.
    echo Код ошибки: %errorlevel%
    echo Проверьте логи в папке logs\
    pause
)

endlocal
