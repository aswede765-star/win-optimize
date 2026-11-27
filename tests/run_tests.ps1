#Requires -Version 5.1
<#
.SYNOPSIS
    Автотест Windows Ultimate Optimizer
.DESCRIPTION
    Статические и безопасные динамические проверки: структура, синтаксис, функции меню,
    загрузка модулей, конфиг, диагностика, логирование, бэкапы, защита служб,
    запрещённые конструкции, Start.bat, кодировка.
    Настройки системы не изменяются.
.NOTES
    Запуск: powershell -ExecutionPolicy Bypass -File "tests\run_tests.ps1"
    Код возврата: 0 - все проверки пройдены, 1 - есть ошибки
#>

param([switch]$NoPause)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$script:TestRoot = Split-Path -Parent $PSScriptRoot
$script:Results = @()
$script:Passed = 0
$script:Failed = 0
$script:Warned = 0
$script:StartTime = Get-Date
$script:Interactive = [Environment]::UserInteractive -and ($Host.Name -notlike "*ISE*")
if ([Console]::IsInputRedirected) { $script:Interactive = $false }

$script:ModuleList = @(
    "Logging.ps1", "Restore.ps1", "SystemInfo.ps1", "Performance.ps1", "Gaming.ps1",
    "Services.ps1", "Network.ps1", "Privacy.ps1", "Cleanup.ps1", "PowerPlan.ps1",
    "Storage.ps1", "Startup.ps1", "Benchmark.ps1", "Update.ps1", "Settings.ps1"
)

$script:MenuFunction = @(
    "Invoke-SafeOptimization", "Invoke-GamingOptimization", "Invoke-PerformanceOptimization",
    "Invoke-CPUOptimization", "Invoke-RAMOptimization", "Invoke-GPUOptimization",
    "Invoke-StorageOptimization", "Invoke-NetworkOptimization", "Invoke-ServicesManagement",
    "Invoke-StartupManagement", "Invoke-SystemCleanup", "Invoke-PrivacyOptimization",
    "Show-SystemDiagnostics", "Invoke-Benchmark", "Show-ChangeHistory",
    "Invoke-Restore", "Invoke-UpdateCheck", "Invoke-Settings"
)

function Add-TestResult {
    param([string]$Name, [ValidateSet("PASS", "FAIL", "WARN")][string]$Status, [string]$Details = "")

    switch ($Status) {
        "PASS" { $script:Passed++; $color = "Green"; $mark = "PASS" }
        "FAIL" { $script:Failed++; $color = "Red";   $mark = "FAIL" }
        "WARN" { $script:Warned++; $color = "Yellow"; $mark = "WARN" }
    }

    $n = $script:Results.Count + 1
    Write-Host ("[{0,2}] {1,-38} {2}" -f $n, $Name, $mark) -ForegroundColor $color
    if ($Details) {
        foreach ($line in ($Details -split "`n")) { Write-Host "      $line" -ForegroundColor Gray }
    }

    $script:Results += [pscustomobject]@{
        Test = $Name; Status = $Status; Details = $Details
        Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    }
}

function Invoke-Check {
    param([string]$Name, [scriptblock]$Block)

    try {
        $r = & $Block
        if ($r -is [hashtable]) { Add-TestResult -Name $Name -Status $r.Status -Details $r.Details }
        elseif ($r -is [bool]) { Add-TestResult -Name $Name -Status $(if ($r) { "PASS" } else { "FAIL" }) }
        else {
            $type = if ($null -eq $r) { "null" } else { $r.GetType().Name }
            Add-TestResult -Name $Name -Status "FAIL" -Details "Проверка вернула '$type' вместо hashtable/bool - это считается ошибкой"
        }
    }
    catch {
        Add-TestResult -Name $Name -Status "FAIL" -Details $_.Exception.Message
    }
}

# Модули грузим один раз в верхней области видимости:
# если делать это внутри Invoke-Check, функции исчезают вместе с дочерней областью
$script:RootPath = $script:TestRoot
$script:CurrentProfile = "SAFE"
try {
    $script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
catch { $script:IsAdmin = $false }

$cfgPath = Join-Path $script:TestRoot "config\settings.json"
if (Test-Path $cfgPath) {
    try { $script:Config = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $script:Config = $null }
}
$script:Version = if ($script:Config) { [string]$script:Config.version } else { "1.5.0" }

$script:LoadedModules = @()
$script:LoadErrors = @()
foreach ($m in $script:ModuleList) {
    $path = Join-Path $script:TestRoot "modules\$m"
    if (-not (Test-Path $path)) { $script:LoadErrors += "$m (нет файла)"; continue }
    $oldPref = $ErrorActionPreference
    try {
        $Error.Clear()
        $ErrorActionPreference = 'Stop'
        . $path 6>$null
        $script:LoadedModules += $m
        if ($Error.Count -gt 0) {
            $script:LoadErrors += "$m : $($Error[0].Exception.Message)"
        }
    }
    catch { $script:LoadErrors += "$m : $($_.Exception.Message)" }
    finally { $ErrorActionPreference = $oldPref }
}

Clear-Host
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host " WINDOWS ULTIMATE OPTIMIZER - АВТОТЕСТ" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "Каталог: $script:TestRoot" -ForegroundColor Gray
Write-Host "Режим: только чтение системы (создаётся и удаляется тестовый бэкап)" -ForegroundColor Gray
Write-Host ""

# 1. Структура
Invoke-Check -Name "Структура файлов" -Block {
    $need = @("Start.bat", "Optimizer.ps1", "config\settings.json", "README.md", "CHANGELOG.md", "UPDATES.txt", "tests\run_tests.ps1")
    $dirs = @("modules", "config", "backups", "logs", "reports", "tests")
    $missing = @()

    foreach ($f in $need) { if (-not (Test-Path (Join-Path $script:TestRoot $f))) { $missing += $f } }
    foreach ($m in $script:ModuleList) { if (-not (Test-Path (Join-Path $script:TestRoot "modules\$m"))) { $missing += "modules\$m" } }
    foreach ($d in $dirs) { if (-not (Test-Path (Join-Path $script:TestRoot $d))) { $missing += "каталог $d" } }

    if ($missing.Count -eq 0) { return @{ Status = "PASS"; Details = "Файлов и каталогов проверено: $($need.Count + $script:ModuleList.Count + $dirs.Count)" } }
    return @{ Status = "FAIL"; Details = "Отсутствует: $($missing -join ', ')" }
}

# 2. Синтаксис
Invoke-Check -Name "Синтаксис PowerShell" -Block {
    $files = @(Get-ChildItem -Path $script:TestRoot -Filter "*.ps1" -Recurse -ErrorAction Stop)
    $problems = @()

    foreach ($f in $files) {
        $errors = $null; $tokens = $null
        $text = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8
        $null = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
        if ($errors -and $errors.Count -gt 0) {
            foreach ($e in $errors) { $problems += "$($f.Name):$($e.Extent.StartLineNumber) $($e.Message)" }
        }
    }

    if ($problems.Count -eq 0) { return @{ Status = "PASS"; Details = "Разобрано файлов: $($files.Count)" } }
    return @{ Status = "FAIL"; Details = (($problems | Select-Object -First 6) -join "`n") }
}

# 3. Определение функций меню + дубликаты
Invoke-Check -Name "Функции главного меню" -Block {
    $defs = @{}
    $duplicates = @()

    foreach ($m in $script:ModuleList) {
        $path = Join-Path $script:TestRoot "modules\$m"
        if (-not (Test-Path $path)) { continue }

        $errors = $null; $tokens = $null
        $text = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
        $funcs = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)

        foreach ($fn in $funcs) {
            if ($defs.ContainsKey($fn.Name)) { $duplicates += "$($fn.Name): $($defs[$fn.Name]) и $m" }
            else { $defs[$fn.Name] = $m }
        }
    }

    $missing = @($script:MenuFunction | Where-Object { -not $defs.ContainsKey($_) })

    if ($missing.Count -gt 0) { return @{ Status = "FAIL"; Details = "Не найдены: $($missing -join ', ')" } }
    if ($duplicates.Count -gt 0) { return @{ Status = "FAIL"; Details = "Дубли определений (перекрывают друг друга):`n$(($duplicates | Select-Object -First 5) -join "`n")" } }
    return @{ Status = "PASS"; Details = "Все 18 функций меню определены, дублей нет" }
}

# 4. Загрузка модулей
Invoke-Check -Name "Загрузка модулей" -Block {
    if ($script:LoadErrors.Count -gt 0) {
        return @{ Status = "FAIL"; Details = ($script:LoadErrors -join "`n") }
    }
    return @{ Status = "PASS"; Details = "Загружено: $($script:LoadedModules.Count)/$($script:ModuleList.Count)" }
}

# 5. Функции доступны после загрузки
Invoke-Check -Name "Разрешение вызовов меню" -Block {
    $missing = @($script:MenuFunction | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) })
    if ($missing.Count -eq 0) { return @{ Status = "PASS"; Details = "Все вызовы меню разрешаются в команды" } }
    return @{ Status = "FAIL"; Details = "Не разрешаются: $($missing -join ', ')" }
}

# 6. Конфигурация
Invoke-Check -Name "Конфигурация JSON" -Block {
    $path = Join-Path $script:TestRoot "config\settings.json"
    if (-not (Test-Path $path)) { return @{ Status = "FAIL"; Details = "settings.json не найден" } }

    try { $c = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { return @{ Status = "FAIL"; Details = "Невалидный JSON: $($_.Exception.Message)" } }

    $need = @("version", "language", "backup", "logging", "safety", "profiles", "modules")
    $missing = @($need | Where-Object { -not $c.PSObject.Properties[$_] })
    if ($missing.Count -gt 0) { return @{ Status = "FAIL"; Details = "Нет секций: $($missing -join ', ')" } }

    if ([string]$c.version -ne $script:Version) {
        return @{ Status = "FAIL"; Details = "Версия конфига $($c.version) != $($script:Version)" }
    }
    $moduleCount = @($c.modules.PSObject.Properties).Count
    if ($moduleCount -ne 14) {
        return @{ Status = "FAIL"; Details = "Модулей в конфиге $moduleCount, ожидается 14" }
    }

    if ($c.updateServer -and $c.updateServer -notmatch '^https://') {
        return @{ Status = "WARN"; Details = "updateServer задан без HTTPS - обновления будут отклонены" }
    }
    return @{ Status = "PASS"; Details = "Все секции на месте" }
}

# 7. Диагностика
Invoke-Check -Name "Диагностика системы" -Block {
    if (-not (Get-Command Get-SystemInfo -ErrorAction SilentlyContinue)) { return @{ Status = "FAIL"; Details = "Get-SystemInfo недоступна" } }

    $info = Get-SystemInfo
    if (-not $info) { return @{ Status = "FAIL"; Details = "Вернулся null" } }

    $need = @("WindowsVersion", "CPUInfo", "RAMInfo", "GPUs", "Storage", "DeviceType", "PowerPlan")
    $missing = @($need | Where-Object { -not $info.ContainsKey($_) })
    if ($missing.Count -gt 0) { return @{ Status = "FAIL"; Details = "Нет полей: $($missing -join ', ')" } }

    $gpuCount = @($info.GPUs).Count
    $details = "ОС: $($info.WindowsVersion)`nCPU: $($info.CPUInfo.Model)`nRAM: $($info.RAMInfo.TotalGB) ГБ | GPU: $gpuCount"
    if ($gpuCount -eq 0) { return @{ Status = "WARN"; Details = "$details`nGPU не обнаружены - проверьте на машине с видеокартой" } }
    return @{ Status = "PASS"; Details = $details }
}

# 8. Логирование
Invoke-Check -Name "Логирование" -Block {
    if (-not (Get-Command Write-Log -ErrorAction SilentlyContinue)) { return @{ Status = "FAIL"; Details = "Write-Log недоступна" } }
    if (Get-Command Initialize-Logging -ErrorAction SilentlyContinue) { Initialize-Logging 6>$null }

    $marker = "AUTOTEST_$(Get-Date -Format 'yyyyMMdd_HHmmss_fff')_$PID"
    $originalLogPath = $script:LogPath
    # Изолированный файл: параллельные экземпляры теста не должны мешать друг другу
    $probeLog = Join-Path $script:RootPath "logs\autotest_$marker.log"
    $script:LogPath = $probeLog

    try {
        Write-Log -Level "INFO" -Module "AutoTest" -Operation "Probe" -Status "SUCCESS" -Message $marker

        if (-not (Test-Path $probeLog)) { return @{ Status = "FAIL"; Details = "Лог-файл не создан" } }

        $tail = @()
        for ($attempt = 0; $attempt -lt 5; $attempt++) {
            try { $tail = @(Get-Content $probeLog -Encoding UTF8 -Tail 20 -ErrorAction Stop); break }
            catch {
                if ($attempt -ge 4) { return @{ Status = "FAIL"; Details = "Лог занят другим процессом: $($_.Exception.Message)" } }
                Start-Sleep -Milliseconds 100
            }
        }
        if ($tail -match $marker) { return @{ Status = "PASS"; Details = "Запись найдена: $(Split-Path $probeLog -Leaf)" } }
        return @{ Status = "FAIL"; Details = "Запись не найдена (возможно, логирование отключено в конфиге)" }
    }
    finally {
        $script:LogPath = $originalLogPath
        Remove-Item -LiteralPath $probeLog -Force -ErrorAction SilentlyContinue
    }
}

# 9. Бэкап: создание, чтение, RemoveValues, удаление
Invoke-Check -Name "Система бэкапов" -Block {
    if (-not (Get-Command New-Backup -ErrorAction SilentlyContinue)) { return @{ Status = "FAIL"; Details = "New-Backup недоступна" } }

    $marker = "AT_$(Get-Date -Format 'yyyyMMdd_HHmmss_fff')_$PID"
    $data = @{ Path = "HKCU:\Software\WuoAutotestProbe"; Values = @{}; RemoveValues = @("ProbeValue"); Marker = $marker }

    $path = New-Backup -Category "system" -Description "AUTOTEST временная копия" -Data $data 6>$null
    if (-not $path -or -not (Test-Path $path)) { return @{ Status = "FAIL"; Details = "Бэкап не создан (проверьте backup.enabled в конфиге)" } }

    try {
        $read = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($read.Data.Marker -ne $marker) { return @{ Status = "FAIL"; Details = "Данные не совпали при чтении" } }
        if (-not $read.Data.RemoveValues) { return @{ Status = "WARN"; Details = "RemoveValues не сериализуется - откат созданных значений может не работать" } }
        return @{ Status = "PASS"; Details = "Создание, чтение и RemoveValues в порядке" }
    }
    finally {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    }
}

# 9b. Сжатые бэкапы и точка восстановления
Invoke-Check -Name "Сжатие бэкапов и точка восстановления" -Block {
    if (-not (Get-Command New-Backup -ErrorAction SilentlyContinue) -or
        -not (Get-Command Read-WuoBackup -ErrorAction SilentlyContinue) -or
        -not (Get-Command New-WuoRestorePoint -ErrorAction SilentlyContinue)) {
        return @{ Status = "FAIL"; Details = "Нужные функции не загружены" }
    }

    $path = $null
    $oldCompress = $script:Config.backup.compressBackups
    try {
        $marker = "ATZ_$(Get-Date -Format 'yyyyMMdd_HHmmss_fff')_$PID"
        $script:Config.backup.compressBackups = $true
        $path = New-Backup -Category "system" -Description "AUTOTEST сжатый бэкап" -Data @{ Marker = $marker } 6>$null
        if (-not $path -or -not (Test-Path $path)) { return @{ Status = "FAIL"; Details = "Сжатый бэкап не создан" } }
        if ($path -notlike '*.zip') { return @{ Status = "FAIL"; Details = "Ожидался .zip, получен $path" } }

        $read = Read-WuoBackup -Path $path
        if ($read.Data.Marker -ne $marker) { return @{ Status = "FAIL"; Details = "Данные из ZIP не совпали" } }

        $listed = @(Get-BackupList -Category "system" | Where-Object { $_.FilePath -eq $path })
        if ($listed.Count -eq 0) { return @{ Status = "FAIL"; Details = "Сжатый бэкап не виден в списке" } }

        return @{ Status = "PASS"; Details = "ZIP создаётся, читается и отображается в списке; функция точки восстановления доступна" }
    }
    finally {
        $script:Config.backup.compressBackups = $oldCompress
        if ($path -and (Test-Path $path)) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
}

# 10. Защита критических служб
Invoke-Check -Name "Защита критических служб" -Block {
    if (-not $script:CriticalServices) { return @{ Status = "FAIL"; Details = "Список CriticalServices не загружен" } }

    $must = @("WinDefend", "MpsSvc", "BFE", "wuauserv", "BITS", "RpcSs", "EventLog", "Dnscache", "Dhcp", "Winmgmt", "CryptSvc", "TrustedInstaller")
    $missing = @($must | Where-Object { $script:CriticalServices -notcontains $_ })

    if ($missing.Count -gt 0) { return @{ Status = "FAIL"; Details = "Не защищены: $($missing -join ', ')" } }

    $autoUnsafe = @()
    if ($script:OptionalServices) {
        foreach ($o in $script:OptionalServices) {
            if ($o.AutoSafe -and $script:CriticalServices -contains $o.Name) { $autoUnsafe += $o.Name }
        }
    }
    if ($autoUnsafe.Count -gt 0) { return @{ Status = "FAIL"; Details = "Критические службы в авто-списке: $($autoUnsafe -join ', ')" } }

    return @{ Status = "PASS"; Details = "Защищено служб: $($script:CriticalServices.Count)" }
}

# 11. Запрещённые конструкции
Invoke-Check -Name "Запрещённые конструкции" -Block {
    $rules = @(
        @{ Pattern = 'Win32PrioritySeparation';                         Level = "FAIL"; Why = "агрессивный твик планировщика" },
        @{ Pattern = 'SystemResponsiveness';                            Level = "FAIL"; Why = "недоказанный MMCSS-твик" },
        @{ Pattern = 'Scheduling Category';                             Level = "FAIL"; Why = "недоказанный твик приоритетов" },
        @{ Pattern = 'DisableDeleteNotify\s+1';                         Level = "FAIL"; Why = "отключение TRIM" },
        @{ Pattern = 'Restart-Computer';                                Level = "FAIL"; Why = "принудительная перезагрузка" },
        @{ Pattern = 'Stop-Computer';                                   Level = "FAIL"; Why = "выключение ПК" },
        @{ Pattern = 'bcdedit';                                         Level = "FAIL"; Why = "правка загрузки ради FPS" },
        @{ Pattern = 'Set-MpPreference.*Disable';                       Level = "FAIL"; Why = "отключение Defender" },
        @{ Pattern = 'Set-NetFirewallProfile.*Enabled\s+False';         Level = "FAIL"; Why = "отключение брандмауэра" },
        @{ Pattern = 'InitialSize\s*=\s*0';                             Level = "FAIL"; Why = "отключение файла подкачки" },
        @{ Pattern = 'MaximumSize\s*=\s*0';                             Level = "FAIL"; Why = "отключение файла подкачки" },
        @{ Pattern = 'System.Management.Automation.RegistryValueKind';  Level = "FAIL"; Why = "несуществующий тип" },
        @{ Pattern = 'Invoke-Expression';                               Level = "WARN"; Why = "исполнение строк, лучше избегать" },
        @{ Pattern = 'Get-WmiObject';                                   Level = "WARN"; Why = "устаревший командлет, нужен CIM" },
        @{ Pattern = 'Win32Priority|GPUPriority';                       Level = "WARN"; Why = "проверить обоснованность" }
    )

    $targets = @(Get-ChildItem -Path (Join-Path $script:TestRoot "modules") -Filter "*.ps1" -ErrorAction Stop)
    $targets += Get-ChildItem -Path $script:TestRoot -Filter "*.ps1" -File -ErrorAction SilentlyContinue
    $targets = @($targets | Select-Object -Unique FullName)

    $fails = @(); $warns = @()

    foreach ($f in $targets) {
        $lines = Get-Content -LiteralPath $f.FullName -Encoding UTF8
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = ($lines[$i] -split '#', 2)[0]
            if ($line -match '^\s*$') { continue }

            # Строки вывода - это текст, а не выполняемые твики
            if ($line -match '^\s*(Write-Host|Write-Warning|Write-Output|Write-Log|Write-Error|Write-Verbose)\b') { continue }
            if ($line -notmatch '(Set-|New-|Remove-|Add-|Start-|Stop-|Restart-|Enable-|Disable-|Invoke-|reg\s|bcdedit|fsutil|netsh|sc\.exe|=)') { continue }

            foreach ($r in $rules) {
                if ($line -match $r.Pattern) {
                    $msg = "$($f.Name):$($i + 1) $($r.Why)"
                    if ($r.Level -eq "FAIL") { $fails += $msg } else { $warns += $msg }
                }
            }
        }
    }

    if ($fails.Count -gt 0) { return @{ Status = "FAIL"; Details = (($fails | Select-Object -First 8) -join "`n") } }
    if ($warns.Count -gt 0) { return @{ Status = "WARN"; Details = (($warns | Select-Object -First 6) -join "`n") } }
    return @{ Status = "PASS"; Details = "Запрещённых конструкций не найдено" }
}

# 12. Start.bat
Invoke-Check -Name "Безопасность Start.bat" -Block {
    $path = Join-Path $script:TestRoot "Start.bat"
    if (-not (Test-Path $path)) { return @{ Status = "FAIL"; Details = "Start.bat не найден" } }

    $text = Get-Content $path -Raw -Encoding UTF8
    $issues = @()

    if ($text -match '!\w+!' -and $text -notmatch 'enabledelayedexpansion') { $issues += "delayed expansion без setlocal" }
    if ($text -notmatch 'ArgumentList\s+.*(noadmin|elevated)') { $issues += "нет защиты от цикла повышения прав" }
    if ($text -notmatch 'cd\s+/d\s+"%~dp0"') { $issues += "нет перехода в каталог скрипта" }
    if ($text -notmatch 'ExecutionPolicy\s+Bypass') { $issues += "не задана политика запуска" }
    if ($text -match 'goto\s+:?(CHECK|START)\b') { $issues += "возможен бесконечный цикл" }

    if ($issues.Count -eq 0) { return @{ Status = "PASS"; Details = "Циклов нет, запуск корректный" } }
    return @{ Status = "FAIL"; Details = ($issues -join "`n") }
}

# 13. Кодировка
Invoke-Check -Name "Кодировка и кириллица" -Block {
    # BOM обязателен: Windows PowerShell 5.1 без него читает кириллицу как ANSI
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    $self = (Get-Item $PSCommandPath).FullName
    $files = @(Get-ChildItem -Path $script:TestRoot -Filter "*.ps1" -Recurse -ErrorAction Stop |
        Where-Object { $_.FullName -ne $self })
    $bad = @()

    foreach ($f in $files) {
        $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
        if (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) {
            $bad += "$($f.Name): нет UTF-8 BOM"
            continue
        }
        try {
            # Строгий декодер ловит реально битые байты, а не просто наличие
            # подозрительных последовательностей в исходнике самого теста
            $null = $utf8Strict.GetString($bytes, 3, $bytes.Length - 3)
        }
        catch {
            $bad += "$($f.Name): некорректные байты UTF-8"
        }
    }

    if ($bad.Count -eq 0) { return @{ Status = "PASS"; Details = "Проверено файлов: $($files.Count), все с BOM и валидным UTF-8" } }
    return @{ Status = "FAIL"; Details = (($bad | Select-Object -First 5) -join "`n") }
}

# Итог
$elapsed = [math]::Round(((Get-Date) - $script:StartTime).TotalSeconds, 1)

Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ("ИТОГ: PASS {0} | WARN {1} | FAIL {2}   ({3} сек)" -f $script:Passed, $script:Warned, $script:Failed, $elapsed) -ForegroundColor $(if ($script:Failed -eq 0) { "Green" } else { "Red" })

if ($script:Failed -eq 0 -and $script:Warned -eq 0) {
    Write-Host "Статические и безопасные проверки пройдены." -ForegroundColor Green
}
elseif ($script:Failed -eq 0) {
    Write-Host "Ошибок нет, но есть предупреждения - просмотрите их выше." -ForegroundColor Yellow
}
else {
    Write-Host "Есть ошибки. Исправьте их перед использованием программы." -ForegroundColor Red
}

Write-Host ""
Write-Host "Автотест НЕ проверяет: реальные изменения реестра, откат, работу служб," -ForegroundColor Gray
Write-Host "оптимизацию дисков, смену DNS. Это проверяется вручную на виртуальной машине." -ForegroundColor Gray
Write-Host "================================================================" -ForegroundColor Cyan

$reportsPath = Join-Path $script:TestRoot "reports"
if (-not (Test-Path $reportsPath)) { New-Item -ItemType Directory -Path $reportsPath -Force | Out-Null }

$reportFile = Join-Path $reportsPath ("autotest_{0}.json" -f (Get-Date -Format "yyyyMMdd_HHmmss_fff"))
try {
    @{
        Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        Passed = $script:Passed; Warned = $script:Warned; Failed = $script:Failed
        ElapsedSec = $elapsed; Results = $script:Results
    } | ConvertTo-Json -Depth 6 | Out-File -FilePath $reportFile -Encoding UTF8
    Write-Host "Отчёт: $reportFile" -ForegroundColor Gray
}
catch {}

if ($script:Interactive -and -not $NoPause) {
    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

exit $(if ($script:Failed -gt 0) { 1 } else { 0 })
