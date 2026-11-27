<#
.SYNOPSIS
    Модуль электропитания, CPU и RAM
.DESCRIPTION
    Схемы питания, состояние процессора, анализ RAM, файл подкачки.
    Без отключения подкачки, без очистки standby-памяти, без твиков планировщика
#>

function Get-WuoPowerPlan {
    <#
    .SYNOPSIS
        Разбор вывода powercfg /list (не зависит от локали)
    #>

    $plans = @()
    try {
        $raw = (powercfg /list) 2>&1
        foreach ($line in $raw) {
            $s = [string]$line
            if ($s -match '([a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12})') {
                $guid = $matches[1]
                $name = "Без имени"
                if ($s -match '\(([^)]+)\)') { $name = $matches[1] }
                $plans += [pscustomobject]@{
                    Guid   = $guid
                    Name   = $name.Trim()
                    Active = ($s -match '\*\s*$')
                }
            }
        }
    }
    catch {
        Write-Host "[ОШИБКА] powercfg недоступен: $_" -ForegroundColor Red
    }

    return $plans
}

function Set-WuoPowerPlan {
    <#
    .SYNOPSIS
        Активация схемы. Если шаблона нет в списке - дублируем и берём НОВЫЙ GUID
    #>

    param(
        [Parameter(Mandatory=$true)][string]$TemplateGuid,
        [Parameter(Mandatory=$true)][string]$FriendlyName,
        [switch]$AllowDuplicate
    )

    Write-Host "`n[INFO] Схема питания: $FriendlyName" -ForegroundColor Cyan

    if (-not (Test-AdminRequired)) { return }

    $plans = @(Get-WuoPowerPlan)
    if ($plans.Count -eq 0) {
        Write-Host "[ОШИБКА] Не удалось получить список схем" -ForegroundColor Red
        return
    }

    $active = $plans | Where-Object { $_.Active } | Select-Object -First 1
    if ($active -and $active.Guid -eq $TemplateGuid) {
        Write-Host "[SKIP] Схема '$FriendlyName' уже активна" -ForegroundColor Gray
        return
    }

    $targetGuid = $null
    $existing = $plans | Where-Object { $_.Guid -eq $TemplateGuid } | Select-Object -First 1

    if ($existing) {
        $targetGuid = $existing.Guid
    }
    elseif ($AllowDuplicate) {
        Write-Host "[INFO] Схема отсутствует в списке - создаю копию из шаблона" -ForegroundColor Yellow
        $out = (powercfg /duplicatescheme $TemplateGuid) 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[ОШИБКА] Не удалось создать схему: $($out -join ' ')" -ForegroundColor Red
            return
        }
        $text = $out -join " "
        if ($text -match '([a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12})') {
            $targetGuid = $matches[1]
        }
        if (-not $targetGuid) {
            Write-Host "[ОШИБКА] Не удалось разобрать GUID новой схемы" -ForegroundColor Red
            return
        }
    }
    else {
        Write-Host "[ОШИБКА] Схема '$FriendlyName' недоступна в этой системе" -ForegroundColor Red
        Write-Host "[INFO] На устройствах с Modern Standby набор схем ограничен производителем" -ForegroundColor Yellow
        return
    }

    # Предупреждение для ноутбуков
    if ($script:SystemInfo -and $script:SystemInfo.DeviceType -eq "Ноутбук") {
        Write-Host "[WARNING] На ноутбуке эта схема увеличит нагрев и расход батареи" -ForegroundColor Yellow
    }

    if (Test-WuoDryRun) { return }

    $backup = Backup-PowerPlan -Description "Схема питания перед переключением на '$FriendlyName'"
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    powercfg /setactive $targetGuid
    if ($LASTEXITCODE -eq 0) {
        Write-Log -Level "SUCCESS" -Module "PowerPlan" -Operation "SetPowerPlan" -Status "SUCCESS" -Message $FriendlyName -NewValue $targetGuid
        Write-Host "[OK] Активирована схема: $FriendlyName" -ForegroundColor Green
    }
    else {
        Write-Host "[ОШИБКА] powercfg не смог активировать схему $targetGuid" -ForegroundColor Red
    }
}

function Get-WuoProcessorState {
    <#
    .SYNOPSIS
        Чтение минимального/максимального состояния процессора (AC и DC)
    #>

    $result = @{ AcMin = $null; DcMin = $null; AcMax = $null; DcMax = $null }

    foreach ($setting in @(@{ Key = "PROCTHROTTLEMIN"; Field = "Min" }, @{ Key = "PROCTHROTTLEMAX"; Field = "Max" })) {
        try {
            $text = (powercfg /query SCHEME_CURRENT SUB_PROCESSOR $setting.Key) 2>&1 | Out-String
            $lines = @($text -split "`r?`n")

            # Надёжнее искать подписи AC/DC. Раньше брались последние два hex-числа,
            # но если в выводе появится лишнее число - сместится всё чтение
            $acLine = @($lines | Where-Object { $_ -match 'Current AC Power Setting Index|от сети' })[-1]
            $dcLine = @($lines | Where-Object { $_ -match 'Current DC Power Setting Index|от батарей' })[-1]

            $acFound = $false
            if ($acLine -and $acLine -match '0x([0-9a-fA-F]{8})') {
                $result["Ac$($setting.Field)"] = [Convert]::ToInt32($Matches[1], 16)
                $acFound = $true
            }
            if ($dcLine -and $dcLine -match '0x([0-9a-fA-F]{8})') {
                $result["Dc$($setting.Field)"] = [Convert]::ToInt32($Matches[1], 16)
            }
            elseif ($acFound -and -not $dcLine) {
                # Резервный путь для других локализаций: текущие значения исходят последними
                $hits = [regex]::Matches($text, '0x([0-9a-fA-F]{8})')
                if ($hits.Count -ge 2) {
                    $result["Dc$($setting.Field)"] = [Convert]::ToInt32($hits[$hits.Count - 1].Groups[1].Value, 16)
                }
            }
        }
        catch {}
    }

    return $result
}

function Set-WuoProcessorState {
    <#
    .SYNOPSIS
        Установка состояния процессора. По умолчанию только от сети (AC)
    #>

    param(
        [Parameter(Mandatory=$true)][ValidateRange(1, 100)][int]$Minimum,
        [Parameter(Mandatory=$true)][ValidateRange(1, 100)][int]$Maximum,
        [switch]$ApplyToBattery
    )

    if ($Minimum -gt $Maximum) {
        Write-Host "[ОШИБКА] Минимум не может быть больше максимума" -ForegroundColor Red
        return
    }

    if (-not (Test-AdminRequired)) { return }

    $current = Get-WuoProcessorState
    Write-Host "`nТекущие значения (AC): минимум $($current.AcMin)%, максимум $($current.AcMax)%" -ForegroundColor White

    if ($current.AcMin -eq $Minimum -and $current.AcMax -eq $Maximum -and -not $ApplyToBattery) {
        Write-Host "[SKIP] Значения уже установлены" -ForegroundColor Gray
        return
    }

    if ($Minimum -eq 100) {
        Write-Host "[WARNING] Минимум 100% отключает снижение частоты в простое: больше тепла и шума" -ForegroundColor Yellow
        Write-Host "[INFO] На FPS в играх это обычно не влияет - загруженный CPU и так работает на максимуме" -ForegroundColor Yellow
    }

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "Установить минимум $Minimum%, максимум $Maximum%? (y/n)"
    if (-not $confirm) { return }

    # Бэкап с исходными индексами (расширенный формат power)
    $activeGuid = $null
    $plans = @(Get-WuoPowerPlan)
    $active = $plans | Where-Object { $_.Active } | Select-Object -First 1
    if ($active) { $activeGuid = $active.Guid }

    $backup = New-Backup -Category "power" -Description "Состояние процессора перед изменением" -Data @{
        ActiveGuid = $activeGuid
        Processor  = $current
    }
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    try {
        $failedCmd = $null
        foreach ($cmd in @(
            @('/setacvalueindex', 'PROCTHROTTLEMIN', $Minimum),
            @('/setacvalueindex', 'PROCTHROTTLEMAX', $Maximum)
        )) {
            $null = & powercfg $cmd[0] SCHEME_CURRENT SUB_PROCESSOR $cmd[1] ([int]$cmd[2]) 2>&1
            if ($LASTEXITCODE -ne 0) { $failedCmd = "$($cmd[0]) $($cmd[1])"; break }
        }

        if ($ApplyToBattery -and -not $failedCmd) {
            foreach ($cmd in @(
                @('/setdcvalueindex', 'PROCTHROTTLEMIN', $Minimum),
                @('/setdcvalueindex', 'PROCTHROTTLEMAX', $Maximum)
            )) {
                $null = & powercfg $cmd[0] SCHEME_CURRENT SUB_PROCESSOR $cmd[1] ([int]$cmd[2]) 2>&1
                if ($LASTEXITCODE -ne 0) { $failedCmd = "$($cmd[0]) $($cmd[1])"; break }
            }
        }

        if (-not $failedCmd) {
            $null = & powercfg /setactive SCHEME_CURRENT 2>&1
            if ($LASTEXITCODE -ne 0) { $failedCmd = '/setactive' }
        }

        if (-not $failedCmd) {
            Write-Log -Level "SUCCESS" -Module "PowerPlan" -Operation "SetProcessorState" -Status "SUCCESS" -OriginalValue "AC $($current.AcMin)/$($current.AcMax)" -NewValue "AC $Minimum/$Maximum"
            Write-Host "[OK] Установлено: минимум $Minimum%, максимум $Maximum% (AC)" -ForegroundColor Green
            if ($ApplyToBattery) { Write-Host "[OK] Те же значения применены к работе от батареи" -ForegroundColor Green }
        }
        else {
            Write-Host "[ОШИБКА] Не удалось выполнить powercfg $failedCmd (код $LASTEXITCODE)" -ForegroundColor Red
            Write-Log -Level "ERROR" -Module "PowerPlan" -Operation "SetProcessorState" -Status "FAILED" -Message "powercfg $failedCmd"
        }
    }
    catch {
        Write-Log -Level "ERROR" -Module "PowerPlan" -Operation "SetProcessorState" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] $_" -ForegroundColor Red
    }
}

function Invoke-CPUOptimization {
    <#
    .SYNOPSIS
        Пункт 4 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║              ОПТИМИЗАЦИЯ ПРОЦЕССОРА                            ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        $cpu = $script:SystemInfo.CPUInfo
        Write-Host "`n  Модель:      $($cpu.Model)" -ForegroundColor White
        Write-Host "  Ядра/Потоки: $($cpu.Cores)/$($cpu.Threads)" -ForegroundColor White
        Write-Host "  Макс. частота: $($cpu.MaxClockSpeed)" -ForegroundColor White

        $state = Get-WuoProcessorState
        Write-Host "  Состояние CPU (AC): минимум $($state.AcMin)%, максимум $($state.AcMax)%" -ForegroundColor White

        Write-Host "`n  1. Схема 'Высокая производительность'" -ForegroundColor White
        Write-Host "  2. Схема 'Сбалансированная'" -ForegroundColor White
        Write-Host "  3. Схема 'Максимальная производительность' (если доступна)" -ForegroundColor White
        Write-Host "  4. Показать все схемы питания" -ForegroundColor White
        Write-Host "  5. Замерить текущую загрузку CPU (5 сек)" -ForegroundColor White
        Write-Host "  6. Состояние процессора: 5% / 100% (штатный режим)" -ForegroundColor White
        Write-Host "  7. Состояние процессора: 100% / 100% (без снижения в простое)" -ForegroundColor White
        Write-Host "  8. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Set-WuoPowerPlan -TemplateGuid "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c" -FriendlyName "Высокая производительность" -AllowDuplicate }
            "2" { Set-WuoPowerPlan -TemplateGuid "381b4222-f694-41f0-9685-ff5bb260df2e" -FriendlyName "Сбалансированная" }
            "3" { Set-WuoPowerPlan -TemplateGuid "e9a42b02-d5df-448d-aa00-03f14749eb61" -FriendlyName "Максимальная производительность" -AllowDuplicate }
            "4" { Show-WuoPowerPlanList }
            "5" { Show-WuoCpuLoad }
            "6" { Set-WuoProcessorState -Minimum 5   -Maximum 100 }
            "7" { Set-WuoProcessorState -Minimum 100 -Maximum 100 }
            "8" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

function Show-WuoPowerPlanList {
    $plans = @(Get-WuoPowerPlan)

    if ($plans.Count -eq 0) {
        Write-Host "[INFO] Схемы не получены" -ForegroundColor Yellow
        return
    }

    Write-Host "`nСхемы электропитания:" -ForegroundColor Cyan
    foreach ($p in $plans) {
        $mark = if ($p.Active) { " * АКТИВНА" } else { "" }
        $color = if ($p.Active) { "Green" } else { "White" }
        Write-Host "  $($p.Name)$mark" -ForegroundColor $color
        Write-Host "    GUID: $($p.Guid)" -ForegroundColor Gray
    }

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Show-WuoCpuLoad {
    Write-Host "`n[INFO] Замер загрузки CPU (5 секунд)..." -ForegroundColor Cyan

    $samples = @()
    for ($i = 0; $i -lt 5; $i++) {
        try {
            $load = (Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop |
                     Measure-Object -Property LoadPercentage -Average).Average
            if ($null -ne $load) {
                $samples += [double]$load
                Write-Host "  $($i + 1) сек: $([math]::Round($load,1))%" -ForegroundColor Gray
            }
        }
        catch {}
        Start-Sleep -Seconds 1
    }

    if ($samples.Count -eq 0) {
        Write-Host "[ОШИБКА] Данные счётчика CPU недоступны" -ForegroundColor Red
        return
    }

    $avg = [math]::Round(($samples | Measure-Object -Average).Average, 1)
    $min = [math]::Round(($samples | Measure-Object -Minimum).Minimum, 1)
    $max = [math]::Round(($samples | Measure-Object -Maximum).Maximum, 1)

    Write-Host "`n  Средняя: $avg% | Мин: $min% | Макс: $max%" -ForegroundColor Green
    Write-Host "[INFO] Win32_Processor.LoadPercentage - усреднение за интервал опроса WMI" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Invoke-RAMOptimization {
    <#
    .SYNOPSIS
        Пункт 5 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║         ОПТИМИЗАЦИЯ ОПЕРАТИВНОЙ ПАМЯТИ                         ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        $ram = Get-RAMInfo
        Write-Host "`n  Всего:        $($ram.TotalGB) ГБ" -ForegroundColor White
        Write-Host "  Используется: $($ram.UsedGB) ГБ ($($ram.UsagePercent)%)" -ForegroundColor White
        Write-Host "  Свободно:     $($ram.FreeGB) ГБ" -ForegroundColor White

        Write-Host "`n  1. Топ процессов по потреблению RAM" -ForegroundColor White
        Write-Host "  2. Состояние файла подкачки и виртуальной памяти" -ForegroundColor White
        Write-Host "  3. Настроить файл подкачки" -ForegroundColor White
        Write-Host "  4. Почему память 'занята' - пояснение" -ForegroundColor White
        Write-Host "  5. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Show-WuoTopRamProcess }
            "2" { Show-WuoPageFileInfo }
            "3" { Set-WuoPageFileConfig }
            "4" { Show-WuoMemoryExplanation }
            "5" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

function Show-WuoTopRamProcess {
    Write-Host "`n[Топ-15 процессов по рабочему набору памяти]" -ForegroundColor Cyan
    Write-Host ("{0,-32} {1,12} {2,8}" -f "Процесс", "RAM (МБ)", "PID") -ForegroundColor Yellow
    Write-Host ("-" * 54) -ForegroundColor Gray

    try {
        Get-Process -ErrorAction Stop |
            Sort-Object WorkingSet64 -Descending |
            Select-Object -First 15 |
            ForEach-Object {
                $ramMB = [math]::Round($_.WorkingSet64 / 1MB, 1)
                $name = if ($_.ProcessName.Length -gt 32) { $_.ProcessName.Substring(0, 30) + ".." } else { $_.ProcessName }
                $color = if ($ramMB -gt 700) { "Red" } elseif ($ramMB -gt 200) { "Yellow" } else { "White" }
                Write-Host ("{0,-32} {1,12} {2,8}" -f $name, $ramMB, $_.Id) -ForegroundColor $color
            }
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось получить список процессов: $_" -ForegroundColor Red
    }

    Write-Host "`n[INFO] Working Set включает разделяемые страницы - сумма по процессам больше реальной занятой RAM" -ForegroundColor Yellow
    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Show-WuoPageFileInfo {
    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         ФАЙЛ ПОДКАЧКИ И ВИРТУАЛЬНАЯ ПАМЯТЬ                     ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $mode = if ($cs.AutomaticManagedPagefile) { "Управляется системой (рекомендуется)" } else { "Задан вручную" }
        Write-Host "`n  Режим: $mode" -ForegroundColor White
    }
    catch {
        Write-Host "`n  Режим: данные недоступны" -ForegroundColor Gray
    }

    try {
        $settings = @(Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction Stop)
        if ($settings.Count -gt 0) {
            Write-Host "`n[Явные настройки]" -ForegroundColor Yellow
            foreach ($s in $settings) {
                $init = if ($s.InitialSize -eq 0) { "по выбору системы" } else { "$($s.InitialSize) МБ" }
                $max  = if ($s.MaximumSize -eq 0) { "по выбору системы" } else { "$($s.MaximumSize) МБ" }
                Write-Host "  $($s.Name): начальный $init, максимальный $max" -ForegroundColor White
            }
        }
        else {
            Write-Host "`n[INFO] Явных настроек нет - размер выбирает Windows" -ForegroundColor Yellow
        }
    }
    catch {
        Write-Host "`n[INFO] Win32_PageFileSetting недоступен" -ForegroundColor Gray
    }

    try {
        $usage = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction Stop)
        if ($usage.Count -gt 0) {
            Write-Host "`n[Фактическое использование]" -ForegroundColor Yellow
            foreach ($u in $usage) {
                Write-Host "  $($u.Name): размер $($u.AllocatedBaseSize) МБ, используется $($u.CurrentUsage) МБ, пик $($u.PeakUsage) МБ" -ForegroundColor White
            }
        }
        else {
            Write-Host "`n[INFO] Активные файлы подкачки не найдены" -ForegroundColor Yellow
        }
    }
    catch {}

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $commitLimitGB = [math]::Round($os.TotalVirtualMemorySize / 1MB, 2)
        $commitFreeGB  = [math]::Round($os.FreeVirtualMemory / 1MB, 2)
        $commitUsedGB  = [math]::Round($commitLimitGB - $commitFreeGB, 2)
        Write-Host "`n[Виртуальная память (commit)]" -ForegroundColor Yellow
        Write-Host "  Лимит: $commitLimitGB ГБ | Занято: $commitUsedGB ГБ | Свободно: $commitFreeGB ГБ" -ForegroundColor White
    }
    catch {}

    Write-Host "`n[Рекомендации]" -ForegroundColor Cyan
    Write-Host "  - Не отключайте файл подкачки: часть приложений требует commit-память даже при свободной RAM" -ForegroundColor White
    Write-Host "  - Режим 'Управляется системой' подходит большинству конфигураций" -ForegroundColor White
    Write-Host "  - Фиксированный размер имеет смысл только при нехватке места на диске" -ForegroundColor White

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Set-WuoPageFileConfig {
    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         НАСТРОЙКА ФАЙЛА ПОДКАЧКИ                               ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    if (-not (Test-AdminRequired)) { return }

    Write-Host "`n  1. Управляется системой (рекомендуется)" -ForegroundColor White
    Write-Host "  2. Задать свой размер на системном диске" -ForegroundColor White
    Write-Host "  0. Отмена" -ForegroundColor White
    Write-Host "`n[INFO] Вариант 'отключить подкачку' отсутствует намеренно" -ForegroundColor Yellow

    $choice = Read-Host "`nВыбор"
    if ($choice -notin @("1", "2")) { return }

    $drive = $env:SystemDrive
    $initialMB = 0
    $maximumMB = 0

    if ($choice -eq "2") {
        $initInput = Read-Host "Начальный размер, МБ (минимум 512)"
        $maxInput  = Read-Host "Максимальный размер, МБ (>= начального)"

        if (-not [int]::TryParse($initInput, [ref]$initialMB) -or -not [int]::TryParse($maxInput, [ref]$maximumMB)) {
            Write-Host "[ОШИБКА] Нужно ввести целые числа" -ForegroundColor Red
            return
        }
        if ($initialMB -lt 512) {
            Write-Host "[ОШИБКА] Начальный размер меньше 512 МБ - отклонено для стабильности системы" -ForegroundColor Red
            return
        }
        if ($maximumMB -lt $initialMB) {
            Write-Host "[ОШИБКА] Максимальный размер меньше начального" -ForegroundColor Red
            return
        }

        try {
            $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$drive'" -ErrorAction Stop
            $freeMB = [math]::Round($disk.FreeSpace / 1MB)
            if ($maximumMB -gt ($freeMB * 0.8)) {
                Write-Host "[ОШИБКА] На $drive свободно $freeMB МБ - заданный размер слишком велик" -ForegroundColor Red
                return
            }
        }
        catch {
            Write-Host "[INFO] Не удалось проверить свободное место на $drive - проверка пропущена" -ForegroundColor Yellow
        }
    }

    if (Test-WuoDryRun) { return }

    Write-Host "`n[WARNING] Изменение применится после перезагрузки (перезагрузка не выполняется автоматически)" -ForegroundColor Yellow
    $confirm = Confirm-WuoDangerousAction -Prompt "Продолжить? (y/n)"
    if (-not $confirm) { return }

    # Бэкап текущих настроек подкачки
    $backupData = @{ Kind = "pagefile"; Drive = $drive; AutomaticManaged = $null; Settings = @() }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        $backupData.AutomaticManaged = [bool]$cs.AutomaticManagedPagefile
    }
    catch {}
    try {
        foreach ($s in @(Get-CimInstance Win32_PageFileSetting -ErrorAction Stop)) {
            $backupData.Settings += @{ Name = $s.Name; InitialSize = [int]$s.InitialSize; MaximumSize = [int]$s.MaximumSize }
        }
    }
    catch {}

    $backup = New-Backup -Category "system" -Description "Файл подкачки перед изменением" -Data $backupData
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop

        if ($choice -eq "1") {
            Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop
            Write-Host "[OK] Включён режим 'Управляется системой'" -ForegroundColor Green
            Write-Log -Level "SUCCESS" -Module "PowerPlan" -Operation "SetPageFile" -Status "SUCCESS" -NewValue "SystemManaged"
        }
        else {
            Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $false } -ErrorAction Stop

            $name = "$drive\pagefile.sys"
            $settings = @(Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction SilentlyContinue)
            $target = $settings | Where-Object { $_.Name -eq $name } | Select-Object -First 1

            if ($target) {
                Set-CimInstance -InputObject $target -Property @{ InitialSize = $initialMB; MaximumSize = $maximumMB } -ErrorAction Stop
            }
            else {
                # При системном режиме экземпляра Win32_PageFileSetting нет - создаём
                try {
                    New-CimInstance -ClassName Win32_PageFileSetting -Property @{ Name = $name; InitialSize = $initialMB; MaximumSize = $maximumMB } -ErrorAction Stop | Out-Null
                }
                catch {
                    Set-WmiInstance -Class Win32_PageFileSetting -Arguments @{ Name = $name; InitialSize = $initialMB; MaximumSize = $maximumMB } -ErrorAction Stop | Out-Null
                }
            }

            Write-Host "[OK] Задан размер на $drive : $initialMB - $maximumMB МБ" -ForegroundColor Green
            Write-Log -Level "SUCCESS" -Module "PowerPlan" -Operation "SetPageFile" -Status "SUCCESS" -NewValue "$initialMB/$maximumMB MB"
        }

        Write-Host "[INFO] Перезагрузите систему вручную для применения" -ForegroundColor Yellow
        Write-Host "[INFO] Откат: пункт 16 главного меню (бэкап 'Файл подкачки перед изменением')" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "PowerPlan" -Operation "SetPageFile" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось изменить настройки: $_" -ForegroundColor Red
        Write-Host "[INFO] Бэкап сохранён: $backup" -ForegroundColor Yellow
    }
}

function Restore-WuoPageFileFromBackup {
    <#
    .SYNOPSIS
        Откат файла подкачки (вызывается из Restore.ps1 для category=system, Kind=pagefile)
    #>

    param([object]$Data)

    if (-not (Test-AdminRequired)) { return }

    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop

        if ($Data.AutomaticManaged -eq $true) {
            Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop
            Write-Host "[OK] Подкачка возвращена в режим 'Управляется системой'" -ForegroundColor Green
            return
        }

        Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $false } -ErrorAction Stop

        if (-not $Data.Settings -or @($Data.Settings).Count -eq 0) {
            Write-Host "[INFO] В бэкапе не было явных настроек размера - оставлен системный режим" -ForegroundColor Yellow
            Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop
            return
        }

        foreach ($s in @($Data.Settings)) {
            $existing = @(Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction SilentlyContinue) |
                        Where-Object { $_.Name -eq $s.Name } | Select-Object -First 1

            if ($existing) {
                Set-CimInstance -InputObject $existing -Property @{ InitialSize = [int]$s.InitialSize; MaximumSize = [int]$s.MaximumSize } -ErrorAction Stop
            }
            else {
                $props = @{ Name = $s.Name; InitialSize = [int]$s.InitialSize; MaximumSize = [int]$s.MaximumSize }
                try {
                    New-CimInstance -ClassName Win32_PageFileSetting -Property $props -ErrorAction Stop | Out-Null
                }
                catch {
                    # На некоторых системах провайдер CIM не создаёт экземпляр -
                    # используем тот же fallback, что и при применении настроек
                    $null = Set-WmiInstance -Class Win32_PageFileSetting -Arguments $props -ErrorAction Stop
                }
            }
            Write-Host "[OK] Восстановлено: $($s.Name) $($s.InitialSize)/$($s.MaximumSize) МБ" -ForegroundColor Green
        }

        Write-Host "[INFO] Требуется перезагрузка для применения" -ForegroundColor Yellow
    }
    catch {
        Write-Host "[ОШИБКА] Откат подкачки не удался: $_" -ForegroundColor Red
        # Возвращаем системное управление, иначе ПК может остаться без pagefile
        try {
            $cs2 = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
            Set-CimInstance -InputObject $cs2 -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop
            Write-Host "[INFO] Включено системное управление файлом подкачки" -ForegroundColor Yellow
        }
        catch {}
    }
}

function Show-WuoMemoryExplanation {
    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         ПОЧЕМУ ПАМЯТЬ ВЫГЛЯДИТ 'ЗАНЯТОЙ'                       ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Write-Host "`n  Windows использует свободную RAM как кэш (standby list)." -ForegroundColor White
    Write-Host "  Это ускоряет повторный запуск программ и чтение файлов." -ForegroundColor White
    Write-Host "  При запросе памяти приложением кэш отдаётся мгновенно." -ForegroundColor White

    Write-Host "`n  Поэтому 'мало свободной RAM' в диспетчере задач - нормально." -ForegroundColor Yellow
    Write-Host "  Показатель, который важен: commit (виртуальная память) и жёсткие ошибки страниц." -ForegroundColor Yellow

    Write-Host "`n[Чего программа НЕ делает]" -ForegroundColor Cyan
    Write-Host "  - Не очищает standby-память: это выбрасывает полезный кэш и замедляет систему" -ForegroundColor Gray
    Write-Host "  - Не использует сторонние 'RAM cleaner' утилиты" -ForegroundColor Gray
    Write-Host "  - Не отключает файл подкачки и механизмы управления памятью" -ForegroundColor Gray
    Write-Host "  - Не меняет приоритеты всех процессов подряд" -ForegroundColor Gray

    Write-Host "`n[Что реально помогает]" -ForegroundColor Cyan
    Write-Host "  - Закрыть неиспользуемые приложения и вкладки браузера" -ForegroundColor White
    Write-Host "  - Убрать лишнее из автозагрузки (пункт 10)" -ForegroundColor White
    Write-Host "  - Добавить физическую RAM, если commit регулярно упирается в лимит" -ForegroundColor White

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}
