<#
.SYNOPSIS
    Модуль оптимизации производительности
.DESCRIPTION
    Визуальные эффекты, фоновые приложения, Game Mode, планировщик, проводник
#>

function Invoke-PerformanceOptimization {
    <#
    .SYNOPSIS
        Пункт 3 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║          ОПТИМИЗАЦИЯ ПРОИЗВОДИТЕЛЬНОСТИ                        ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        Write-Host "`n  1. Настройка визуальных эффектов" -ForegroundColor White
        Write-Host "  2. Отключение фоновых приложений" -ForegroundColor White
        Write-Host "  3. Включение игрового режима" -ForegroundColor White
        Write-Host "  4. Отключение телеметрии в планировщике" -ForegroundColor White
        Write-Host "  5. Настройка быстродействия" -ForegroundColor White
        Write-Host "  6. Отключение анимаций Windows" -ForegroundColor White
        Write-Host "  7. Оптимизация проводника" -ForegroundColor White
        Write-Host "  8. Анализ фоновой нагрузки" -ForegroundColor White
        Write-Host "  9. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        if ($choice -in @("1","2","3","4","5","6","7") -and (Test-WuoDryRun)) { continue }

        switch ($choice) {
            "1" { Set-VisualEffects -Mode "Performance" }
            "2" { Disable-BackgroundApps }
            "3" { Enable-GameMode }
            "4" { Optimize-TaskScheduler }
            "5" { Set-PerformanceOptions }
            "6" { Disable-WindowsAnimations }
            "7" { Optimize-Explorer }
            "8" { Show-BackgroundLoad }
            "9" { return }
            default {
                Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red
                Start-Sleep -Seconds 1
            }
        }
    }
}

function Set-VisualEffects {
    <#
    .SYNOPSIS
        Настройка визуальных эффектов через VisualFXSetting
    #>

    param(
        [ValidateSet("Performance", "Appearance", "Custom")]
        [string]$Mode = "Performance"
    )

    Write-Host "`n[INFO] Настройка визуальных эффектов..." -ForegroundColor Cyan

    $visualFXPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects"
    $advancedPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"

    # Бэкапим обе ветки, которые меняем (даже если их ещё нет)
    foreach ($p in @($visualFXPath, $advancedPath)) {
        $backupPath = Backup-RegistryKey -Path $p -Description "Визуальные эффекты ($p)"
        if (-not $backupPath) {
            Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
            return
        }
    }

    try {
        if (-not (Test-Path $visualFXPath)) {
            New-Item -Path $visualFXPath -Force -ErrorAction Stop | Out-Null
        }

        switch ($Mode) {
            "Performance" {
                # 2 = "Обеспечить наилучшее быстродействие"
                Set-ItemProperty -Path $visualFXPath -Name "VisualFXSetting" -Value 2 -Type DWord -ErrorAction Stop

                if (-not (Test-Path $advancedPath)) {
                    New-Item -Path $advancedPath -Force | Out-Null
                }
                Set-ItemProperty -Path $advancedPath -Name "ListviewAlphaSelect" -Value 0 -Type DWord
                Set-ItemProperty -Path $advancedPath -Name "TaskbarAnimations"   -Value 0 -Type DWord
                Set-ItemProperty -Path $advancedPath -Name "ListviewShadow"      -Value 0 -Type DWord

                Write-Host "[OK] Визуальные эффекты настроены на быстродействие" -ForegroundColor Green
            }
            "Appearance" {
                # 1 = "Восстановить значения по умолчанию" (лучший вид)
                Set-ItemProperty -Path $visualFXPath -Name "VisualFXSetting" -Value 1 -Type DWord -ErrorAction Stop
                Write-Host "[OK] Визуальные эффекты настроены на внешний вид" -ForegroundColor Green
            }
            "Custom" {
                # 3 = пользовательские настройки
                Set-ItemProperty -Path $visualFXPath -Name "VisualFXSetting" -Value 3 -Type DWord -ErrorAction Stop
                Write-Host "[OK] Включён пользовательский режим (настройка через sysdm.cpl)" -ForegroundColor Green
            }
        }

        Write-Log -Level "SUCCESS" -Module "Performance" -Operation "SetVisualEffects" -Status "SUCCESS" -Message "Режим: $Mode" -NewValue $Mode
        Write-Host "[INFO] Часть эффектов применится после перезапуска проводника или входа в систему" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "Performance" -Operation "SetVisualEffects" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось настроить визуальные эффекты: $_" -ForegroundColor Red
    }
}

function Disable-BackgroundApps {
    <#
    .SYNOPSIS
        Отключение фоновых UWP-приложений (GlobalUserDisabled)
    #>

    Write-Host "`n[INFO] Отключение фоновых приложений..." -ForegroundColor Cyan

    $regPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications"
    $searchPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Search"

    foreach ($p in @($regPath, $searchPath)) {
        $backupPath = Backup-RegistryKey -Path $p -Description "Фоновые приложения ($p)"
        if (-not $backupPath) {
            Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
            return
        }
    }

    try {
        if (-not (Test-Path $regPath)) {
            New-Item -Path $regPath -Force -ErrorAction Stop | Out-Null
        }

        Set-ItemProperty -Path $regPath -Name "GlobalUserDisabled" -Value 1 -Type DWord -ErrorAction Stop

        if (Test-Path $searchPath) {
            Set-ItemProperty -Path $searchPath -Name "BackgroundAppGlobalToggle" -Value 0 -Type DWord -ErrorAction SilentlyContinue
        }

        Write-Log -Level "SUCCESS" -Module "Performance" -Operation "DisableBackgroundApps" -Status "SUCCESS" -NewValue "GlobalUserDisabled=1"
        Write-Host "[OK] Фоновые приложения отключены" -ForegroundColor Green
        Write-Host "[INFO] Уведомления некоторых UWP-приложений могут перестать приходить в фоне" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "Performance" -Operation "DisableBackgroundApps" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось отключить фоновые приложения: $_" -ForegroundColor Red
    }
}

function Enable-GameMode {
    <#
    .SYNOPSIS
        Включение Windows Game Mode
    #>

    Write-Host "`n[INFO] Включение игрового режима..." -ForegroundColor Cyan

    $gameBarPath = "HKCU:\Software\Microsoft\GameBar"

    $backupPath = Backup-RegistryKey -Path $gameBarPath -Description "Игровой режим (GameBar)"
    if (-not $backupPath) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    try {
        if (-not (Test-Path $gameBarPath)) {
            New-Item -Path $gameBarPath -Force -ErrorAction Stop | Out-Null
        }

        Set-ItemProperty -Path $gameBarPath -Name "AllowAutoGameMode"   -Value 1 -Type DWord -ErrorAction Stop
        Set-ItemProperty -Path $gameBarPath -Name "AutoGameModeEnabled" -Value 1 -Type DWord -ErrorAction Stop

        # ВАЖНО: GameDVR_Enabled=1 в GameConfigStore включает фоновую запись игр.
        # Это не игровой режим, а Game DVR, поэтому значение здесь не трогаем.
        Write-Log -Level "SUCCESS" -Module "Performance" -Operation "EnableGameMode" -Status "SUCCESS" -NewValue "AutoGameModeEnabled=1"
        Write-Host "[OK] Игровой режим Windows включён" -ForegroundColor Green
        Write-Host "[INFO] Game DVR (фоновая запись) этим не включается и остаётся как был" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "Performance" -Operation "EnableGameMode" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось включить игровой режим: $_" -ForegroundColor Red
    }
}

function Optimize-TaskScheduler {
    <#
    .SYNOPSIS
        Отключение задач телеметрии. Задачи обслуживания дисков НЕ трогаем
    #>

    Write-Host "`n[INFO] Отключение задач телеметрии..." -ForegroundColor Cyan

    if (-not (Test-AdminRequired)) { return }

    if (-not (Get-Command Disable-ScheduledTask -ErrorAction SilentlyContinue)) {
        Write-Host "[ОШИБКА] Командлет Disable-ScheduledTask недоступен в этой системе" -ForegroundColor Red
        return
    }

    # Только сбор данных. DiskDiagnosticDataCollector исключён - это обслуживание дисков
    $tasksToDisable = @(
        @{ Path = "\Microsoft\Windows\Application Experience\"; Name = "Microsoft Compatibility Appraiser" },
        @{ Path = "\Microsoft\Windows\Application Experience\"; Name = "ProgramDataUpdater" },
        @{ Path = "\Microsoft\Windows\Autochk\";                Name = "Proxy" },
        @{ Path = "\Microsoft\Windows\Customer Experience Improvement Program\"; Name = "Consolidator" },
        @{ Path = "\Microsoft\Windows\Customer Experience Improvement Program\"; Name = "UsbCeip" }
    )

    # Бэкап исходного состояния задач в формате категории startup,
    # чтобы откат действительно включал задачи обратно (раньше категория system не откатывалась)
    $taskStates = @()
    foreach ($task in $tasksToDisable) {
        try {
            $existing = Get-ScheduledTask -TaskPath $task.Path -TaskName $task.Name -ErrorAction Stop
            # Уже отключённые задачи НЕ бэкапим: иначе откат включит то,
            # что было отключено до запуска программы
            if ($existing.State -eq 'Disabled') { continue }
            $taskStates += @{
                Type = "ScheduledTask"
                Name = $task.Name
                Path = $task.Path
            }
        }
        catch {}
    }

    if ($taskStates.Count -eq 0) {
        Write-Host "[INFO] Подходящие задачи не найдены (возможно, уже удалены производителем ОС)" -ForegroundColor Yellow
        return
    }

    $backupPath = New-Backup -Category "startup" -Description "Задачи телеметрии перед отключением" -Data $taskStates
    if (-not $backupPath) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    $disabledCount = 0
    foreach ($task in $tasksToDisable) {
        try {
            $existing = Get-ScheduledTask -TaskPath $task.Path -TaskName $task.Name -ErrorAction Stop
            if ($existing.State -eq 'Disabled') {
                Write-Host "[SKIP] Уже отключена: $($task.Name)" -ForegroundColor Gray
                continue
            }
            Disable-ScheduledTask -TaskPath $task.Path -TaskName $task.Name -ErrorAction Stop | Out-Null
            Write-Host "[OK] Отключена: $($task.Name)" -ForegroundColor Green
            $disabledCount++
        }
        catch {
            Write-Host "[SKIP] Недоступна: $($task.Name)" -ForegroundColor Gray
        }
    }

    Write-Log -Level "SUCCESS" -Module "Performance" -Operation "OptimizeTaskScheduler" -Status "SUCCESS" -Message "Отключено задач: $disabledCount"
    Write-Host "`n[OK] Отключено задач: $disabledCount из $($taskStates.Count)" -ForegroundColor Green
    Write-Host "[INFO] Задачи обслуживания дисков и дефрагментации не затронуты" -ForegroundColor Yellow
}

function Set-PerformanceOptions {
    <#
    .SYNOPSIS
        Параметры быстродействия + кэш иконок
    #>

    Write-Host "`n[INFO] Настройка параметров быстродействия..." -ForegroundColor Cyan

    $visualFXPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects"
    $explorerPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer"

    foreach ($p in @($visualFXPath, $explorerPath)) {
        $backupPath = Backup-RegistryKey -Path $p -Description "Параметры быстродействия ($p)"
        if (-not $backupPath) {
            Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
            return
        }
    }

    try {
        if (-not (Test-Path $visualFXPath)) {
            New-Item -Path $visualFXPath -Force | Out-Null
        }
        Set-ItemProperty -Path $visualFXPath -Name "VisualFXSetting" -Value 2 -Type DWord -ErrorAction Stop

        if (-not (Test-Path $explorerPath)) {
            New-Item -Path $explorerPath -Force | Out-Null
        }
        # Max Cached Icons - строковый параметр
        Set-ItemProperty -Path $explorerPath -Name "Max Cached Icons" -Value "4096" -Type String -ErrorAction Stop

        Write-Log -Level "SUCCESS" -Module "Performance" -Operation "SetPerformanceOptions" -Status "SUCCESS"
        Write-Host "[OK] Параметры быстродействия настроены" -ForegroundColor Green
        Write-Host "[INFO] Кэш иконок увеличен до 4096 - применится после перезапуска проводника" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "Performance" -Operation "SetPerformanceOptions" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось настроить параметры: $_" -ForegroundColor Red
    }
}

function Disable-WindowsAnimations {
    <#
    .SYNOPSIS
        Отключение анимаций окон
    #>

    Write-Host "`n[INFO] Отключение анимаций Windows..." -ForegroundColor Cyan

    $desktopPath = "HKCU:\Control Panel\Desktop"
    $metricsPath = "HKCU:\Control Panel\Desktop\WindowMetrics"

    foreach ($p in @($desktopPath, $metricsPath)) {
        $backupPath = Backup-RegistryKey -Path $p -Description "Анимации ($p)"
        if (-not $backupPath) {
            Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
            return
        }
    }

    try {
        if (-not (Test-Path $metricsPath)) {
            New-Item -Path $metricsPath -Force | Out-Null
        }

        # MinAnimate - анимация сворачивания/разворачивания окон
        Set-ItemProperty -Path $metricsPath -Name "MinAnimate" -Value "0" -Type String -ErrorAction Stop

        # MenuShowDelay - задержка меню (безопасный параметр)
        Set-ItemProperty -Path $desktopPath -Name "MenuShowDelay" -Value "100" -Type String -ErrorAction SilentlyContinue

        Write-Log -Level "SUCCESS" -Module "Performance" -Operation "DisableWindowsAnimations" -Status "SUCCESS" -NewValue "MinAnimate=0"
        Write-Host "[OK] Анимации окон отключены" -ForegroundColor Green
        Write-Host "[INFO] UserPreferencesMask не изменяется - это защищает остальные настройки UI" -ForegroundColor Yellow
        Write-Host "[INFO] Применится после выхода из системы или перезапуска проводника" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "Performance" -Operation "DisableWindowsAnimations" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось отключить анимации: $_" -ForegroundColor Red
    }
}

function Optimize-Explorer {
    <#
    .SYNOPSIS
        Настройки проводника: тени, подсказки, альфа-выделение
    #>

    Write-Host "`n[INFO] Оптимизация проводника..." -ForegroundColor Cyan

    $advancedPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"

    if (Test-Path $advancedPath) {
        $backupPath = Backup-RegistryKey -Path $advancedPath -Description "Настройки проводника (Advanced)"
        if (-not $backupPath) {
            Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
            return
        }
    }

    try {
        if (-not (Test-Path $advancedPath)) {
            New-Item -Path $advancedPath -Force -ErrorAction Stop | Out-Null
        }

        Set-ItemProperty -Path $advancedPath -Name "ListviewShadow"      -Value 0 -Type DWord -ErrorAction Stop
        Set-ItemProperty -Path $advancedPath -Name "ListviewAlphaSelect" -Value 0 -Type DWord -ErrorAction Stop
        Set-ItemProperty -Path $advancedPath -Name "ShowInfoTip"         -Value 0 -Type DWord -ErrorAction Stop
        Set-ItemProperty -Path $advancedPath -Name "TaskbarAnimations"   -Value 0 -Type DWord -ErrorAction Stop

        Write-Log -Level "SUCCESS" -Module "Performance" -Operation "OptimizeExplorer" -Status "SUCCESS"
        Write-Host "[OK] Проводник оптимизирован" -ForegroundColor Green
        Write-Host "[INFO] ShowSuperHidden и история документов не изменяются" -ForegroundColor Yellow
        Write-Host "[INFO] Применится после перезапуска проводника" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "Performance" -Operation "OptimizeExplorer" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось оптимизировать проводник: $_" -ForegroundColor Red
    }
}

function Show-BackgroundLoad {
    <#
    .SYNOPSIS
        Анализ фоновой нагрузки - топ процессов по CPU и RAM
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║              АНАЛИЗ ФОНОВОЙ НАГРУЗКИ                           ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    try {
        Write-Host "`n[INFO] Замер загрузки CPU (5 секунд)..." -ForegroundColor Cyan
        $samples = @()
        for ($i = 0; $i -lt 5; $i++) {
            $load = (Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue |
                     Measure-Object -Property LoadPercentage -Average).Average
            if ($null -ne $load) { $samples += $load }
            Start-Sleep -Seconds 1
        }
        if ($samples.Count -gt 0) {
            $avg = [math]::Round(($samples | Measure-Object -Average).Average, 1)
            Write-Host "  Средняя загрузка CPU: $avg%" -ForegroundColor White
        }

        Write-Host "`n[Топ-10 по RAM]" -ForegroundColor Yellow
        Write-Host ("{0,-30} {1,12} {2,8}" -f "Процесс", "RAM (МБ)", "PID") -ForegroundColor Gray
        Write-Host ("-" * 52) -ForegroundColor Gray

        Get-Process -ErrorAction SilentlyContinue |
            Sort-Object WorkingSet64 -Descending |
            Select-Object -First 10 |
            ForEach-Object {
                $ramMB = [math]::Round($_.WorkingSet64 / 1MB, 1)
                $name = if ($_.ProcessName.Length -gt 30) { $_.ProcessName.Substring(0, 28) + ".." } else { $_.ProcessName }
                $color = if ($ramMB -gt 500) { "Red" } elseif ($ramMB -gt 150) { "Yellow" } else { "White" }
                Write-Host ("{0,-30} {1,12} {2,8}" -f $name, $ramMB, $_.Id) -ForegroundColor $color
            }

        Write-Host "`n[Топ-10 по накопленному CPU-времени]" -ForegroundColor Yellow
        Write-Host ("{0,-30} {1,12}" -f "Процесс", "CPU (сек)") -ForegroundColor Gray
        Write-Host ("-" * 44) -ForegroundColor Gray

        Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $null -ne $_.CPU } |
            Sort-Object CPU -Descending |
            Select-Object -First 10 |
            ForEach-Object {
                $name = if ($_.ProcessName.Length -gt 30) { $_.ProcessName.Substring(0, 28) + ".." } else { $_.ProcessName }
                Write-Host ("{0,-30} {1,12}" -f $name, [math]::Round($_.CPU, 1)) -ForegroundColor White
            }

        Write-Host "`n[INFO] CPU-время накопительное с момента старта процесса, не текущая нагрузка" -ForegroundColor Yellow
    }
    catch {
        Write-Host "[ОШИБКА] Анализ не удался: $_" -ForegroundColor Red
    }

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Invoke-SafeOptimization {
    <#
    .SYNOPSIS
        Пункт 1 главного меню - профиль SAFE MODE
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         БЫСТРАЯ БЕЗОПАСНАЯ ОПТИМИЗАЦИЯ (SAFE MODE)             ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Write-Host "`nБудут выполнены операции:" -ForegroundColor Yellow
    Write-Host "  1. Визуальные эффекты -> режим быстродействия" -ForegroundColor White
    Write-Host "  2. Фоновые UWP-приложения -> отключение" -ForegroundColor White
    Write-Host "  3. Игровой режим Windows -> включение" -ForegroundColor White
    Write-Host "  4. Задачи телеметрии -> отключение" -ForegroundColor White
    Write-Host "  5. Анимации окон -> отключение" -ForegroundColor White
    Write-Host "  6. Проводник -> отключение теней и подсказок" -ForegroundColor White

    Write-Host "`nПеред каждым изменением создаётся резервная копия." -ForegroundColor Cyan
    Write-Host "Откат: пункт 16 главного меню." -ForegroundColor Cyan

    if ($script:Config -and $script:Config.safety -and $script:Config.safety.dryRunMode) {
        Write-Host "`n[DRY RUN] Режим предпросмотра включён - изменения НЕ применяются" -ForegroundColor Yellow
        Write-Log -Level "INFO" -Module "Performance" -Operation "SafeOptimization" -Status "DRYRUN" -Message "Предпросмотр без изменений"
        Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
        try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
        return
    }

    $confirm = Confirm-WuoDangerousAction -Prompt "`nПродолжить? (y/n)"
    if (-not $confirm) {
        Write-Host "[ОТМЕНА] Операция отменена" -ForegroundColor Yellow
        return
    }

    $script:CurrentProfile = "SAFE"

    Write-Host "`n[1/6] Визуальные эффекты..." -ForegroundColor Cyan
    Set-VisualEffects -Mode "Performance"

    Write-Host "`n[2/6] Фоновые приложения..." -ForegroundColor Cyan
    Disable-BackgroundApps

    Write-Host "`n[3/6] Игровой режим..." -ForegroundColor Cyan
    Enable-GameMode

    Write-Host "`n[4/6] Задачи телеметрии..." -ForegroundColor Cyan
    Optimize-TaskScheduler

    Write-Host "`n[5/6] Анимации окон..." -ForegroundColor Cyan
    Disable-WindowsAnimations

    Write-Host "`n[6/6] Проводник..." -ForegroundColor Cyan
    Optimize-Explorer

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Green
    Write-Host "║         БЕЗОПАСНАЯ ОПТИМИЗАЦИЯ ЗАВЕРШЕНА                       ║" -ForegroundColor Green
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Green

    Write-Host "`n[INFO] Для применения части настроек нужен перезапуск проводника или вход в систему" -ForegroundColor Yellow
    Write-Host "[INFO] Принудительная перезагрузка НЕ выполняется" -ForegroundColor Yellow
    Write-Host "[INFO] Прирост FPS не гарантируется - измерьте результат через пункт 14" -ForegroundColor Yellow

    Write-Log -Level "SUCCESS" -Module "Performance" -Operation "SafeOptimization" -Status "SUCCESS" -Message "Профиль SAFE применён"

    Write-Host "`nНажмите любую клавишу для возврата в меню..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}
