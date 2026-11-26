#Requires -Version 5.1
<#
.SYNOPSIS
    Windows Ultimate Optimizer - Главный скрипт
.DESCRIPTION
    Профессиональный инструмент оптимизации Windows 10/11
.NOTES
    Версия: 1.0.0
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$script:RootPath = $PSScriptRoot
$script:Version = "1.1.0"
$script:CurrentProfile = "SAFE"

try {
    $script:IsAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
catch {
    $script:IsAdmin = $false
}

# Загрузка конфигурации (до модулей - модули уже должны видеть настройки)
$configPath = Join-Path $script:RootPath "config\settings.json"
if (Test-Path $configPath) {
    try {
        $script:Config = Get-Content $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Write-Host "[OK] Конфигурация загружена" -ForegroundColor Green
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось загрузить конфигурацию" -ForegroundColor Red
        $script:Config = $null
    }
}
else {
    Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Файл конфигурации не найден" -ForegroundColor Yellow
    $script:Config = $null
}

# Подключение модулей
$modulesPath = Join-Path $script:RootPath "modules"
$modules = @(
    "Logging.ps1", "Restore.ps1", "SystemInfo.ps1", "Performance.ps1",
    "Gaming.ps1", "Services.ps1", "Network.ps1", "Privacy.ps1",
    "Cleanup.ps1", "PowerPlan.ps1", "Storage.ps1", "Startup.ps1",
    "Benchmark.ps1", "Update.ps1", "Settings.ps1"
)

# Эти модули нужны всем остальным - отключать их нельзя
$script:MandatoryModules = @("Logging.ps1", "Restore.ps1", "SystemInfo.ps1")
$script:DisabledModules = @()
$script:LoadedModules = @()

foreach ($module in $modules) {
    $modulePath = Join-Path $modulesPath $module
    if (-not (Test-Path $modulePath)) {
        Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Модуль не найден: $module" -ForegroundColor Yellow
        continue
    }

    # Ключ в конфиге записан в camelCase: PowerPlan.ps1 -> powerPlan
    $key = $module -replace '\.ps1$', ''
    $key = $key.Substring(0, 1).ToLowerInvariant() + $key.Substring(1)
    $enabled = $true
    if ($script:Config -and $script:Config.modules) {
        $entry = $script:Config.modules.PSObject.Properties[$key]
        if ($entry -and $entry.Value -and $entry.Value.PSObject.Properties['enabled'] -and $entry.Value.enabled -eq $false) {
            $enabled = $false
        }
    }

    if (-not $enabled -and $script:MandatoryModules -notcontains $module) {
        $script:DisabledModules += $module
        Write-Host "[INFO] Модуль отключён в настройках: $module" -ForegroundColor Yellow
        continue
    }

    try {
        . $modulePath
        $script:LoadedModules += $module
        Write-Host "[OK] Загружен модуль: $module" -ForegroundColor Green
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось загрузить модуль: $module" -ForegroundColor Red
        Write-Host $_.Exception.Message -ForegroundColor Red
    }
}

if ($script:DisabledModules.Count -gt 0) {
    Write-Host "[INFO] Отключено модулей: $($script:DisabledModules.Count). Пункты меню, зависящие от них, будут недоступны." -ForegroundColor Yellow
}

# Инициализация логирования
try { Initialize-Logging } catch { Write-Host "[ОШИБКА] Логирование: $_" -ForegroundColor Red }

# Сбор системной информации с защитой
Write-Host "`n[INFO] Сбор системной информации..." -ForegroundColor Cyan
try {
    $script:SystemInfo = Get-SystemInfo
    if (-not $script:SystemInfo) { throw "SystemInfo вернул null" }
    if (-not $script:SystemInfo.WindowsVersion) { $script:SystemInfo.WindowsVersion = "Неизвестно" }
    if (-not $script:SystemInfo.CPUInfo) {
        $script:SystemInfo.CPUInfo = @{ Model = "Неизвестно"; Cores = 0; Threads = 0; MaxClockSpeed = "?"; CurrentLoad = 0 }
    }
    if (-not $script:SystemInfo.CPUInfo.Model) { $script:SystemInfo.CPUInfo.Model = "Неизвестно" }
    if (-not $script:SystemInfo.RAMInfo) {
        $script:SystemInfo.RAMInfo = @{ TotalGB = 0; FreeGB = 0; UsedGB = 0; UsagePercent = 0 }
    }
    if (-not $script:SystemInfo.GPUs) { $script:SystemInfo.GPUs = @() }
}
catch {
    Write-Host "[ОШИБКА] Не удалось собрать информацию: $_" -ForegroundColor Red
    $script:SystemInfo = @{
        WindowsVersion = "Ошибка диагностики"
        CPUInfo = @{ Model = "Неизвестно"; Cores = 0; Threads = 0; MaxClockSpeed = "?"; CurrentLoad = 0 }
        RAMInfo = @{ TotalGB = 0; FreeGB = 0; UsedGB = 0; UsagePercent = 0 }
        GPUs = @()
        Storage = @()
        Motherboard = @{ Manufacturer = "?"; Product = "?"; SerialNumber = "?" }
        DeviceType = "Неизвестно"
        PowerPlan = "Неизвестно"
        IsAdmin = $script:IsAdmin
    }
}

function Show-Header {
    Clear-Host
    $width = $script:WuoBoxWidth
    if (-not $width) { $width = 64 }

    Write-Host ("╔" + ("═" * $width) + "╗") -ForegroundColor Cyan
    Write-WuoBoxLine -Text "WINDOWS ULTIMATE OPTIMIZER v$($script:Version)" -Color Cyan -Width $width -Center
    Write-Host ("╠" + ("═" * $width) + "╣") -ForegroundColor Cyan

    Write-WuoBoxLine -Text " Windows: $($script:SystemInfo.WindowsVersion)" -Color White -Width $width
    Write-WuoBoxLine -Text " CPU: $($script:SystemInfo.CPUInfo.Model)" -Color White -Width $width

    $gpuName = if ($script:SystemInfo.GPUs -and $script:SystemInfo.GPUs.Count -gt 0 -and $script:SystemInfo.GPUs[0].Name) {
        $script:SystemInfo.GPUs[0].Name
    } else { "Не обнаружено" }
    Write-WuoBoxLine -Text " GPU: $gpuName" -Color White -Width $width

    Write-WuoBoxLine -Text " RAM: $($script:SystemInfo.RAMInfo.TotalGB) ГБ" -Color White -Width $width
    Write-WuoBoxLine -Text " Профиль: $($script:CurrentProfile)" -Color Yellow -Width $width

    $adminText = if ($script:IsAdmin) { "ДА" } else { "НЕТ" }
    $adminColor = if ($script:IsAdmin) { 'Green' } else { 'Yellow' }
    Write-WuoBoxLine -Text " Админ: $adminText" -Color $adminColor -Width $width

    Write-Host ("╚" + ("═" * $width) + "╝") -ForegroundColor Cyan
}

function Show-Menu {
    Show-Header
    $width = $script:WuoBoxWidth
    if (-not $width) { $width = 64 }

    Write-Host ("`n┌" + ("─" * $width) + "┐") -ForegroundColor Cyan
    Write-WuoBoxLine -Text "ГЛАВНОЕ МЕНЮ" -Color Cyan -Width $width -Center -Vertical "│"
    Write-Host ("├" + ("─" * $width) + "┤") -ForegroundColor Cyan

    $menuItems = @(
        @("1", "Быстрая безопасная оптимизация"),
        @("2", "Игровая оптимизация"),
        @("3", "Оптимизация производительности Windows"),
        @("4", "Оптимизация процессора"),
        @("5", "Оптимизация оперативной памяти"),
        @("6", "Оптимизация видеокарты"),
        @("7", "Оптимизация SSD/HDD"),
        @("8", "Оптимизация сети"),
        @("9", "Управление службами"),
        @("10", "Управление автозагрузкой"),
        @("11", "Очистка системы"),
        @("12", "Конфиденциальность"),
        @("13", "Диагностика ПК"),
        @("14", "Тестирование производительности"),
        @("15", "История изменений"),
        @("16", "Восстановление настроек"),
        @("17", "Проверка обновлений"),
        @("18", "Настройки программы"),
        @("19", "Выход")
    )

    foreach ($item in $menuItems) {
        $number = $item[0].PadLeft(2)
        Write-WuoBoxLine -Text ("  {0}. {1}" -f $number, $item[1]) -Color White -Width $width -Vertical "│"
    }

    Write-Host ("└" + ("─" * $width) + "┘") -ForegroundColor Cyan
    Write-Host "`nВыберите пункт меню (1-19): " -NoNewline -ForegroundColor Yellow
}

function Invoke-MenuAction {
    param([string]$Choice)

    $actionMap = @{
        "1"  = "Invoke-SafeOptimization"
        "2"  = "Invoke-GamingOptimization"
        "3"  = "Invoke-PerformanceOptimization"
        "4"  = "Invoke-CPUOptimization"
        "5"  = "Invoke-RAMOptimization"
        "6"  = "Invoke-GPUOptimization"
        "7"  = "Invoke-StorageOptimization"
        "8"  = "Invoke-NetworkOptimization"
        "9"  = "Invoke-ServicesManagement"
        "10" = "Invoke-StartupManagement"
        "11" = "Invoke-SystemCleanup"
        "12" = "Invoke-PrivacyOptimization"
        "13" = "Show-SystemDiagnostics"
        "14" = "Invoke-Benchmark"
        "15" = "Show-ChangeHistory"
        "16" = "Invoke-Restore"
        "17" = "Invoke-UpdateCheck"
        "18" = "Invoke-Settings"
    }

    if ($actionMap.ContainsKey($Choice)) {
        $fn = $actionMap[$Choice]
        if (-not (Get-Command $fn -ErrorAction SilentlyContinue)) {
            Write-Host "`n[INFO] Функция $fn недоступна - её модуль отключён в настройках или не загрузился." -ForegroundColor Yellow
            Write-Host "Включите модуль через пункт 18 → Модули (7) и перезапустите программу." -ForegroundColor Gray
            return
        }

        # Точка восстановления создаётся один раз за сеанс перед первым изменяющим действием
        if ([int]$Choice -ge 1 -and [int]$Choice -le 12) {
            try { New-WuoRestorePoint -Reason ("Пункт меню " + $Choice) } catch {}
        }

        & $fn
        return
    }

    switch ($Choice) {
        "19" {
            Write-Host "`n[INFO] Завершение работы..." -ForegroundColor Cyan
            try { Write-Log -Level "INFO" -Module "Main" -Operation "Exit" -Status "SUCCESS" -Message "Программа завершена" } catch {}
            exit 0
        }
        default {
            Write-Host "`n[ОШИБКА] Неверный выбор!" -ForegroundColor Red
            Start-Sleep -Seconds 2
        }
    }
}

try { Write-Log -Level "INFO" -Module "Main" -Operation "Start" -Status "SUCCESS" -Message "Программа запущена" } catch {}

while ($true) {
    try {
        Show-Menu
        $choice = Read-Host
        
        $isValid = $false
        $choiceInt = 0
        
        if ($choice -match '^\s*\d+\s*$') {
            $trimmed = $choice.Trim()
            if ($trimmed.Length -le 2) {
                if ([int]::TryParse($trimmed, [ref]$choiceInt)) {
                    if ($choiceInt -ge 1 -and $choiceInt -le 19) { $isValid = $true }
                }
            }
        }
        
        if ($isValid) {
            Invoke-MenuAction -Choice $choiceInt.ToString()
        }
        else {
            Write-Host "`n[ОШИБКА] Введите число от 1 до 19!" -ForegroundColor Red
            Start-Sleep -Seconds 2
        }
    }
    catch {
        Write-Host "`n[ОШИБКА] Непредвиденная ошибка: $_" -ForegroundColor Red
        Start-Sleep -Seconds 2
    }
}
