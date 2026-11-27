#Requires -Version 5.1
<#
.SYNOPSIS
    Единый лаунчер Windows Ultimate Optimizer
.DESCRIPTION
    Красочное консольное меню с диагностикой состояния и запуском
    всех режимов программы. Запускается через WUO-Launcher.bat.
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSCommandPath
$host.UI.RawUI.WindowTitle = 'Windows Ultimate Optimizer - Launcher'
$width = 68

# Модули нужны для пункта «Оптимизация»: загружаем один раз при старте лаунчера
$script:RootPath = $root
$script:Version = '1.5.0'
$script:CurrentProfile = 'SAFE'
$script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
try {
    $script:Config = Get-Content (Join-Path $root 'config\settings.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
}
catch { $script:Config = $null }

foreach ($m in @('Logging.ps1','Restore.ps1','SystemInfo.ps1','Performance.ps1','Gaming.ps1','Services.ps1','Network.ps1','Privacy.ps1','Cleanup.ps1','PowerPlan.ps1','Storage.ps1','Startup.ps1','Benchmark.ps1','Update.ps1','Settings.ps1')) {
    $mp = Join-Path $root "modules\$m"
    if (Test-Path $mp) { . $mp 6>$null }
}
try { Initialize-Logging 6>$null } catch {}

$script:SimpleMode = $true

function Write-WuoLauncherLine {
    param([string]$Text = '', [string]$Color = 'White', [switch]$Center)
    if ($null -eq $Text) { $Text = '' }
    if ($Text.Length -gt $width) { $Text = $Text.Substring(0, $width - 2) + '..' }
    if ($Center) {
        $pad = $width - $Text.Length
        $left = [int][math]::Floor($pad / 2)
        $right = $pad - $left
        $body = (' ' * $left) + $Text + (' ' * $right)
    }
    else { $body = $Text.PadRight($width) }
    Write-Host ('║' + $body + '║') -ForegroundColor $Color
}

function Write-WuoLauncherBanner {
    param([string]$Title, [string]$Color = 'Cyan')
    Write-Host ('╔' + ('═' * $width) + '╗') -ForegroundColor $Color
    Write-WuoLauncherLine -Text $Title -Color $Color -Center
    Write-Host ('╚' + ('═' * $width) + '╝') -ForegroundColor $Color
}

function Get-WuoLauncherState {
    $cfgPath = Join-Path $root 'config\settings.json'
    $cfg = $null
    try { $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch {}
    return @{
        Admin    = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        Dns      = @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.ServerAddresses } | Select-Object -First 1 -ExpandProperty ServerAddresses) -join ', '
        Evil     = Test-Path 'C:\ProgramData\Windows\Microsoft\RuntimeBroker.exe'
        Tasks    = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -in @('ScheduledDef','ProgramDataUpdate','SvcRestartTaskWindowsLogins') }).Count
        C2       = @(Get-NetTCPConnection -RemoteAddress '196.251.122.57' -ErrorAction SilentlyContinue).Count
        DryRun   = if ($cfg -and $cfg.safety -and $cfg.safety.dryRunMode) { 'ВКЛЮЧЁН' } else { 'выключен' }
        Backups  = @(Get-ChildItem (Join-Path $root 'backups') -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in @('.json', '.zip') -and $_.Name -notlike '*.tmp.zip' }).Count
        Reports  = @(Get-ChildItem (Join-Path $root 'reports') -File -ErrorAction SilentlyContinue).Count
    }
}

function Show-WuoLauncherAdvanced {
    $s = Get-WuoLauncherState

    Clear-Host
    Write-Host ''
    $logoWidth = $width + 2
    Write-Host ('  ╔' + ('═' * $logoWidth) + '╗') -ForegroundColor Cyan
    foreach ($line in @('WINDOWS ULTIMATE OPTIMIZER', '', "ЕДИНЫЙ ЛАУНЧЕР v$($script:Version)")) {
        Write-Host ('  ║  ' + $line.PadRight($logoWidth - 4) + ' ║') -ForegroundColor Cyan
    }
    Write-Host ('  ╚' + ('═' * $logoWidth) + '╝') -ForegroundColor Cyan
    Write-Host ''

    Write-WuoLauncherBanner -Title 'СОСТОЯНИЕ СИСТЕМЫ' -Color DarkCyan
    $adminText = if ($s.Admin) { 'да' } else { 'НЕТ - запусти от имени администратора' }
    Write-WuoLauncherLine -Text ("  Права администратора : $adminText") -Color $(if ($s.Admin) { 'Green' } else { 'Red' })
    $evilText = if ($s.Evil -or $s.Tasks -gt 0) { 'ОБНАРУЖЕНА' } else { 'чисто' }
    Write-WuoLauncherLine -Text ("  Инфекция             : $evilText (задач: $($s.Tasks))") -Color $(if ($s.Evil -or $s.Tasks -gt 0) { 'Red' } else { 'Green' })
    Write-WuoLauncherLine -Text ("  Соединение с C2      : $($s.C2)") -Color $(if ($s.C2 -gt 0) { 'Red' } else { 'Green' })
    Write-WuoLauncherLine -Text ("  DNS                  : $($s.Dns)") -Color White
    Write-WuoLauncherLine -Text ("  Dry Run              : $($s.DryRun)") -Color $(if ($s.DryRun -eq 'ВКЛЮЧЁН') { 'Yellow' } else { 'Green' })
    Write-WuoLauncherLine -Text ("  Бэкапов / отчётов    : $($s.Backups) / $($s.Reports)") -Color White
    Write-Host ''

    Write-WuoLauncherBanner -Title 'ГЛАВНОЕ МЕНЮ' -Color DarkCyan
    Write-WuoLauncherLine -Text '  1. Базовый автофикс       (6 шагов, безопасно)' -Color White
    Write-WuoLauncherLine -Text '  2. Расширенный автофикс   (12 шагов, максимум)' -Color White
    Write-WuoLauncherLine -Text '  3. Открыть программу      (меню из 19 пунктов)' -Color White
    Write-WuoLauncherLine -Text '  4. Проверить систему      (автотест)' -Color White
    Write-WuoLauncherLine -Text '  5. Восстановление         (открыть программу -> п.16)' -Color White
    Write-WuoLauncherLine -Text '  6. Инструкция             (README.md)' -Color White
    Write-WuoLauncherLine -Text '  7. Отчёт автофикса        (последний)' -Color White
    Write-WuoLauncherLine -Text '  8. Оптимизация            (13 разделов)' -Color Green
    Write-WuoLauncherLine -Text '  9. Очистка сохранений     (бэкапы)' -Color Yellow
    Write-WuoLauncherLine -Text ' 10. Простой режим          (назад)' -Color Gray
    Write-WuoLauncherLine -Text '  0. Выход' -Color Gray
    Write-Host ''
}

function Invoke-WuoLauncherAction {
    param([string]$Choice)

    if ($Choice -eq '10') {
        $script:SimpleMode = $true
        return
    }

    if ($Choice -eq '9') {
        if ((Get-Command Invoke-WuoBackupCleanup -ErrorAction SilentlyContinue) -and
            (Get-Command Clear-WuoOldBackups -ErrorAction SilentlyContinue)) {
            Invoke-WuoBackupCleanup
        }
        else {
            Write-Host 'Функция недоступна - модули Settings/Restore не загружены.' -ForegroundColor Yellow
        }
        return
    }

    if ($Choice -eq '8') {
        Invoke-WuoLauncherOptimization
        return
    }

    $scripts = @{
        '1' = @{ File = 'Full-Auto-Fix.bat'; Report = 'logs\full_autofix_result.txt' }
        '2' = @{ File = 'Full-Auto-Fix-All.bat'; Report = 'logs\full_autofix_all_result.txt' }
        '3' = @{ File = 'Start.bat'; Report = $null }
        '4' = @{ File = 'tests\run_tests.ps1'; Report = $null }
        '5' = @{ File = 'Optimizer.ps1'; Report = $null }
        '6' = @{ File = 'README.md'; Report = $null }
        '7' = @{ File = 'logs\full_autofix_all_result.txt'; Report = $null }
    }

    if ($Choice -eq '0') {
        Write-Host "`nДо встречи!" -ForegroundColor Cyan
        exit 0
    }
    if (-not $scripts.ContainsKey($Choice)) {
        Write-Host "`nНеверный выбор." -ForegroundColor Red
        Start-Sleep -Seconds 1
        return
    }

    $item = $scripts[$Choice]
    $target = Join-Path $root $item.File

    if (-not (Test-Path -LiteralPath $target)) {
        Write-Host "`nФайл не найден: $($item.File)" -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }

    if ($Choice -eq '5') {
        Write-Host "`nЗапускаю программу..." -ForegroundColor Cyan
        & $target
        return
    }

    if ($Choice -eq '6' -or $Choice -eq '7') {
        if (-not (Test-Path $target)) {
            Write-Host "`nФайл не найден: $($item.File)" -ForegroundColor Yellow
            Start-Sleep -Seconds 2
            return
        }
        try { Start-Process notepad.exe -ArgumentList "`"$target`"" -ErrorAction Stop }
        catch { Write-Host "[ОШИБКА] $_" -ForegroundColor Red }
        return
    }

    if ($Choice -eq '4') {
        Write-Host "`nЗапускаю автотест..." -ForegroundColor Cyan
        & $target
        $latest = @(Get-ChildItem (Join-Path $root 'reports') -Filter 'autotest_*.json' -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending | Select-Object -First 1)
        if ($latest.Count -gt 0) {
            Write-Host "`nПоследний отчёт: $($latest[0].FullName)" -ForegroundColor Green
        }
        else {
            Write-Host "`nОтчёты лежат в reports\" -ForegroundColor Gray
        }
        return
    }

    if (-not (Test-Path $target)) {
        Write-Host "`nФайл не найден: $($item.File)" -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }

    Write-Host "`nЗапускаю $($item.File) ..." -ForegroundColor Cyan
    if (-not $script:IsAdmin) { Write-Host 'Окно подтверждения Windows - нажмите "Да".' -ForegroundColor Yellow }
    try {
        Start-Process -FilePath $target -WorkingDirectory $root -Wait -ErrorAction Stop
    }
    catch { Write-Host "[ОШИБКА] Не удалось запустить: $_" -ForegroundColor Red }

    if ($item.Report) {
        $report = Join-Path $root $item.Report
        if (Test-Path $report) {
            Write-Host "`nОтчёт: $report" -ForegroundColor Green
        }
    }
}

function Show-WuoLauncherOptimization {
    Write-Host ''
    Write-WuoLauncherBanner -Title 'ОПТИМИЗАЦИЯ' -Color DarkCyan
    Write-WuoLauncherLine -Text '  1. Быстрая безопасная оптимизация' -Color White
    Write-WuoLauncherLine -Text '  2. Игровая оптимизация' -Color White
    Write-WuoLauncherLine -Text '  3. Производительность Windows' -Color White
    Write-WuoLauncherLine -Text '  4. Процессор и схема питания' -Color White
    Write-WuoLauncherLine -Text '  5. Оперативная память' -Color White
    Write-WuoLauncherLine -Text '  6. Видеокарта / HAGS' -Color White
    Write-WuoLauncherLine -Text '  7. SSD / HDD и TRIM' -Color White
    Write-WuoLauncherLine -Text '  8. Сеть и DNS' -Color White
    Write-WuoLauncherLine -Text '  9. Службы' -Color White
    Write-WuoLauncherLine -Text ' 10. Автозагрузка' -Color White
    Write-WuoLauncherLine -Text ' 11. Очистка системы' -Color White
    Write-WuoLauncherLine -Text ' 12. Конфиденциальность' -Color White
    Write-WuoLauncherLine -Text ' 13. МАКС. ПРОИЗВОДИТЕЛЬНОСТЬ  (!)' -Color Yellow
    Write-WuoLauncherLine -Text '  0. Назад' -Color Gray
    Write-Host ''
}

function Invoke-WuoLauncherOptimization {
    $actions = @{
        '1'  = 'Invoke-SafeOptimization'
        '2'  = 'Invoke-GamingOptimization'
        '3'  = 'Invoke-PerformanceOptimization'
        '4'  = 'Invoke-CPUOptimization'
        '5'  = 'Invoke-RAMOptimization'
        '6'  = 'Invoke-GPUOptimization'
        '7'  = 'Invoke-StorageOptimization'
        '8'  = 'Invoke-NetworkOptimization'
        '9'  = 'Invoke-ServicesManagement'
        '10' = 'Invoke-StartupManagement'
        '11' = 'Invoke-SystemCleanup'
        '12' = 'Invoke-PrivacyOptimization'
    }

    while ($true) {
        Show-WuoLauncherOptimization
        $choice = (Read-Host 'Выберите раздел (0 - назад)').Trim()
        if ($choice -eq '0') { return }
        if ($choice -eq '13') {
            Write-Host "`nЗапускаю патч максимальной производительности..." -ForegroundColor Yellow
            Write-Host 'Процессор будет работать на 100% (только на стационарном ПК).' -ForegroundColor Yellow
            $patch = Join-Path $root 'Apply-MaxPerformance.bat'
            if (Test-Path $patch) {
                try { Start-Process -FilePath $patch -WorkingDirectory $root -Wait -ErrorAction Stop }
                catch { Write-Host "[ОШИБКА] $_" -ForegroundColor Red }
                $r = Join-Path $root 'logs\max_performance_result.txt'
                if (Test-Path $r) { Write-Host "`nОтчёт: $r" -ForegroundColor Green }
            }
            Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
            try { $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown') } catch {}
            continue
        }
        if (-not $actions.ContainsKey($choice)) {
            Write-Host 'Неверный выбор.' -ForegroundColor Red
            Start-Sleep -Seconds 1
            continue
        }

        $fn = $actions[$choice]
        if (-not (Get-Command $fn -ErrorAction SilentlyContinue)) {
            Write-Host "`nРаздел недоступен: модуль не загружен (файл отсутствует или ошибка загрузки)." -ForegroundColor Yellow
            Start-Sleep -Seconds 2
            continue
        }

        Write-Host "`nЗапускаю: $fn" -ForegroundColor Cyan
        try {
            if (Get-Command New-WuoRestorePoint -ErrorAction SilentlyContinue) {
                New-WuoRestorePoint -Reason "Launcher: $fn"
            }
            & $fn
        }
        catch { Write-Host "[ОШИБКА] $($_.Exception.Message)" -ForegroundColor Red }
    }
}

function Show-WuoLauncherSimple {
    while ($true) {
        $s = Get-WuoLauncherState
        Clear-Host
        Write-Host ''
        $logoWidth = $width + 2
        Write-Host ('  ╔' + ('═' * $logoWidth) + '╗') -ForegroundColor Cyan
        foreach ($line in @('WINDOWS ULTIMATE OPTIMIZER', '', "ПРОСТОЙ РЕЖИМ v$($script:Version)")) {
            Write-Host ('  ║  ' + $line.PadRight($logoWidth - 4) + ' ║') -ForegroundColor Cyan
        }
        Write-Host ('  ╚' + ('═' * $logoWidth) + '╝') -ForegroundColor Cyan
        Write-Host ''

        $health = if ($s.Evil -or $s.Tasks -gt 0 -or $s.C2 -gt 0) { 'ЕСТЬ ПРОБЛЕМЫ' } else { 'норма' }
        Write-Host "  Состояние: $health | Права: $(if ($s.Admin) { 'да' } else { 'НЕТ' }) | Бэкапов: $($s.Backups)" -ForegroundColor $(if ($health -eq 'норма') { 'Green' } else { 'Yellow' })
        Write-Host ''
        Write-WuoLauncherBanner -Title 'ЧТО СДЕЛАТЬ?' -Color DarkCyan
        Write-WuoLauncherLine -Text '  1. Починить и ускорить ПК (всё сразу)' -Color Green
        Write-WuoLauncherLine -Text '  2. Максимум производительности' -Color White
        Write-WuoLauncherLine -Text '  3. Очистить старые сохранения' -Color White
        Write-WuoLauncherLine -Text '  4. Подробное меню (все возможности)' -Color Gray
        Write-WuoLauncherLine -Text '  0. Выход' -Color Gray
        Write-Host ''

        $choice = (Read-Host 'Выберите (1-4, 0 - выход)').Trim()
        switch ($choice) {
            '0' { exit 0 }
            '1' {
                $scriptSimpleTarget = Join-Path $root 'Full-Auto-Fix-All.bat'
                if (Test-Path -LiteralPath $scriptSimpleTarget) {
                    Write-Host "`nЗапускаю полный автофикс..." -ForegroundColor Cyan
                    try { Start-Process -FilePath $scriptSimpleTarget -WorkingDirectory $root -Wait -ErrorAction Stop }
                    catch { Write-Host "[ОШИБКА] $_" -ForegroundColor Red }
                    $r = Join-Path $root 'logs\full_autofix_all_result.txt'
                    if (Test-Path -LiteralPath $r) { Write-Host "`nОтчёт: $r" -ForegroundColor Green }
                }
                else { Write-Host 'Файл Full-Auto-Fix-All.bat не найден' -ForegroundColor Red; Start-Sleep -Seconds 2 }
            }
            '2' {
                Write-Host '[WARNING] На стационарном ПК CPU будет работать на 100%; на ноутбуке лимит не ставится.' -ForegroundColor Yellow
                $scriptSimpleTarget = Join-Path $root 'Apply-MaxPerformance.bat'
                if (Test-Path -LiteralPath $scriptSimpleTarget) {
                    Write-Host "`nЗапускаю патч производительности..." -ForegroundColor Cyan
                    try { Start-Process -FilePath $scriptSimpleTarget -WorkingDirectory $root -Wait -ErrorAction Stop }
                    catch { Write-Host "[ОШИБКА] $_" -ForegroundColor Red }
                    $r = Join-Path $root 'logs\max_performance_result.txt'
                    if (Test-Path -LiteralPath $r) { Write-Host "`nОтчёт: $r" -ForegroundColor Green }
                }
                else { Write-Host 'Файл Apply-MaxPerformance.bat не найден' -ForegroundColor Red; Start-Sleep -Seconds 2 }
            }
            '3' {
                if ((Get-Command Invoke-WuoBackupCleanup -ErrorAction SilentlyContinue) -and
                    (Get-Command Clear-WuoOldBackups -ErrorAction SilentlyContinue)) {
                    Invoke-WuoBackupCleanup
                }
                else { Write-Host 'Функция недоступна - модули не загружены' -ForegroundColor Yellow; Start-Sleep -Seconds 2 }
            }
            '4' {
                $script:SimpleMode = $false
                return
            }
            default {
                Write-Host 'Неверный выбор.' -ForegroundColor Red
                Start-Sleep -Seconds 1
            }
        }
    }
}

while ($true) {
    if ($script:SimpleMode) {
        Show-WuoLauncherSimple
    }
    else {
        Show-WuoLauncherAdvanced
        $choice = Read-Host 'Выберите пункт (0-10)'
        Invoke-WuoLauncherAction -Choice ($choice.Trim())
    }
}
