<#
.SYNOPSIS
    Модуль игровой оптимизации
.DESCRIPTION
    Game Mode, Game DVR, HAGS, схема питания, диагностика GPU.
    Без MMCSS-твиков и без правки драйверных ключей.
#>

function Get-WuoGamingState {
    <#
    .SYNOPSIS
        Чтение текущего состояния игровых параметров (только чтение)
    #>

    $state = @{
        GameMode      = "Не задано (по умолчанию ОС)"
        GameDVR       = "Не задано (по умолчанию ОС)"
        GameDVRPolicy = "Не задана"
        Hags          = "Неизвестно"
        HagsSupported = $false
        Build         = 0
    }

    try { $state.Build = [int](Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).BuildNumber } catch {}

    # Game Mode
    try {
        $p = Get-ItemProperty -Path "HKCU:\Software\Microsoft\GameBar" -ErrorAction Stop
        if ($null -ne $p.AutoGameModeEnabled) {
            $state.GameMode = if ($p.AutoGameModeEnabled -eq 1) { "Включён" } else { "Отключён" }
        }
    }
    catch {}

    # Game DVR (фоновая запись)
    try {
        $p = Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -ErrorAction Stop
        if ($null -ne $p.AppCaptureEnabled) {
            $state.GameDVR = if ($p.AppCaptureEnabled -eq 1) { "Включён" } else { "Отключён" }
        }
    }
    catch {}

    # Машинная политика Game DVR (если задана админом/доменом)
    try {
        $p = Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -ErrorAction Stop
        if ($null -ne $p.AllowGameDVR) {
            $state.GameDVRPolicy = if ($p.AllowGameDVR -eq 0) { "Запрещена политикой" } else { "Разрешена политикой" }
        }
    }
    catch {}

    # HAGS
    try {
        $p = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -ErrorAction Stop
        if ($null -ne $p.HwSchMode) {
            $state.HagsSupported = $true
            $state.Hags = switch ([int]$p.HwSchMode) {
                2       { "Включён" }
                1       { "Отключён" }
                default { "Неизвестное значение ($($p.HwSchMode))" }
            }
        }
        else {
            $state.Hags = "Параметр неExpose драйвером (не поддерживается)"
        }
    }
    catch {
        $state.Hags = "Нет доступа к ветке GraphicsDrivers"
    }

    return $state
}

function Set-WuoGameMode {
    <#
    .SYNOPSIS
        Включение/отключение Game Mode. Только ключи GameBar, GameDVR не трогаем
    #>

    param([Parameter(Mandatory=$true)][bool]$Enabled)

    $path = "HKCU:\Software\Microsoft\GameBar"
    $value = if ($Enabled) { 1 } else { 0 }
    $action = if ($Enabled) { "включение" } else { "отключение" }

    Write-Host "`n[INFO] Game Mode: $action..." -ForegroundColor Cyan

    if (Test-WuoDryRun) { return }

    # Идемпотентность: проверяем ОБА ключа, которые пишем ниже
    try {
        $props = Get-ItemProperty -Path $path -ErrorAction Stop
        $a = $props.AllowAutoGameMode
        $b = $props.AutoGameModeEnabled
        if ($null -ne $a -and $null -ne $b -and [int]$a -eq $value -and [int]$b -eq $value) {
            Write-Host "[SKIP] Game Mode уже в нужном состоянии" -ForegroundColor Gray
            return
        }
    }
    catch {}

    # Бэкап обязателен всегда: Backup-RegistryKey сам запоминает,
    # что ветки не было, и откат удалит её
    $backup = Backup-RegistryKey -Path $path -Description "Game Mode (GameBar)"
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    try {
        if (-not (Test-Path $path)) { New-Item -Path $path -Force -ErrorAction Stop | Out-Null }

        Set-ItemProperty -Path $path -Name "AllowAutoGameMode"   -Value $value -Type DWord -ErrorAction Stop
        Set-ItemProperty -Path $path -Name "AutoGameModeEnabled" -Value $value -Type DWord -ErrorAction Stop

        Write-Log -Level "SUCCESS" -Module "Gaming" -Operation "SetGameMode" -Status "SUCCESS" -NewValue "AutoGameModeEnabled=$value"
        Write-Host "[OK] Game Mode: $action выполнено" -ForegroundColor Green
    }
    catch {
        Write-Log -Level "ERROR" -Module "Gaming" -Operation "SetGameMode" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось изменить Game Mode: $_" -ForegroundColor Red
    }
}

function Set-WuoGameDVR {
    <#
    .SYNOPSIS
        Управление фоновой записью игр (Game DVR / App Capture)
    #>

    param([Parameter(Mandatory=$true)][bool]$Enabled)

    $dvrPath    = "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR"
    $configPath = "HKCU:\System\GameConfigStore"
    $value = if ($Enabled) { 1 } else { 0 }
    $action = if ($Enabled) { "включение" } else { "отключение" }

    Write-Host "`n[INFO] Game DVR: $action..." -ForegroundColor Cyan

    if (Test-WuoDryRun) { return }

    # Проверка машинной политики - она перекрывает пользовательские настройки
    try {
        $policy = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -ErrorAction Stop).AllowGameDVR
        if ($null -ne $policy) {
            Write-Host "[WARNING] Задана машинная политика AllowGameDVR=$policy - она приоритетнее настроек пользователя" -ForegroundColor Yellow
            Write-Host "[INFO] Политику программа не изменяет (это уровень администратора/домена)" -ForegroundColor Yellow
        }
    }
    catch {}

    # Бэкапим обе ветки, которые собираемся менять (даже если их ещё нет)
    foreach ($p in @($dvrPath, $configPath)) {
        $backup = Backup-RegistryKey -Path $p -Description "Game DVR ($p)"
        if (-not $backup) {
            Write-Host "[ОШИБКА] Бэкап $p не создан - изменение отменено" -ForegroundColor Red
            return
        }
    }

    try {
        if (-not (Test-Path $dvrPath))    { New-Item -Path $dvrPath -Force -ErrorAction Stop | Out-Null }
        if (-not (Test-Path $configPath)) { New-Item -Path $configPath -Force -ErrorAction Stop | Out-Null }

        Set-ItemProperty -Path $dvrPath    -Name "AppCaptureEnabled" -Value $value -Type DWord -ErrorAction Stop
        Set-ItemProperty -Path $configPath -Name "GameDVR_Enabled"   -Value $value -Type DWord -ErrorAction Stop

        Write-Log -Level "SUCCESS" -Module "Gaming" -Operation "SetGameDVR" -Status "SUCCESS" -NewValue "AppCaptureEnabled=$value"
        Write-Host "[OK] Game DVR: $action выполнено" -ForegroundColor Green

        if (-not $Enabled) {
            Write-Host "[INFO] Запись клипов и фоновый захват перестанут работать (Win+G откроется, но запись будет недоступна)" -ForegroundColor Yellow
        }
    }
    catch {
        Write-Log -Level "ERROR" -Module "Gaming" -Operation "SetGameDVR" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось изменить Game DVR: $_" -ForegroundColor Red
    }
}

function Test-WuoHags {
    <#
    .SYNOPSIS
        Проверка HAGS (Hardware Accelerated GPU Scheduling) с оценкой совместимости
    #>

    $state = Get-WuoGamingState

    Write-Host "`n[HAGS - Hardware Accelerated GPU Scheduling]" -ForegroundColor Yellow
    Write-Host "  Состояние:        $($state.Hags)" -ForegroundColor White
    Write-Host "  Сборка Windows:   $($state.Build)" -ForegroundColor White

    $buildOk = $state.Build -ge 19041
    if (-not $buildOk) {
        Write-Host "  Совместимость:    НЕТ - требуется Windows 10 2004 (build 19041) или новее" -ForegroundColor Red
    }
    elseif (-not $state.HagsSupported) {
        Write-Host "  Совместимость:    НЕТ - драйвер GPU не выставил параметр HwSchMode" -ForegroundColor Yellow
        Write-Host "  Причина:          старый драйвер, GPU без поддержки WDDM 2.7+, или виртуальная машина" -ForegroundColor Gray
    }
    else {
        Write-Host "  Совместимость:    ДА - параметр доступен для изменения" -ForegroundColor Green
    }

    Write-Host "`n[INFO] HAGS не даёт гарантированного прироста FPS. На части конфигураций" -ForegroundColor Yellow
    Write-Host "       он снижает задержки, на части - вызывает микрофризы. Проверяйте замерами." -ForegroundColor Yellow

    return $state
}

function Set-WuoHags {
    <#
    .SYNOPSIS
        Изменение HAGS. Только при подтверждённой совместимости, с бэкапом и подтверждением
    #>

    param([Parameter(Mandatory=$true)][bool]$Enabled)

    if (-not (Test-AdminRequired)) { return }

    $state = Test-WuoHags

    if ($state.Build -lt 19041) {
        Write-Host "`n[ОШИБКА] Сборка Windows не поддерживает HAGS - изменение отменено" -ForegroundColor Red
        return
    }
    if (-not $state.HagsSupported) {
        Write-Host "`n[ОШИБКА] Драйвер не поддерживает HAGS - изменение отменено" -ForegroundColor Red
        Write-Host "[INFO] Обновите драйвер GPU с сайта производителя и повторите проверку" -ForegroundColor Yellow
        return
    }

    $path = "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers"
    $value = if ($Enabled) { 2 } else { 1 }

    try {
        $current = [int](Get-ItemProperty -Path $path -Name HwSchMode -ErrorAction Stop).HwSchMode
        if ($current -eq $value) {
            Write-Host "`n[SKIP] HAGS уже в нужном состоянии" -ForegroundColor Gray
            return
        }
    }
    catch {}

    if (Test-WuoDryRun) { return }

    Write-Host "`n[WARNING] Изменение HAGS требует перезагрузки и может повлиять на стабильность графики" -ForegroundColor Yellow
    $confirm = Confirm-WuoDangerousAction -Prompt "Применить HAGS = $($state.Hags) -> $(if($Enabled){'Включён'}else{'Отключён'})? (y/n)"
    if (-not $confirm) {
        Write-Host "[ОТМЕНА] Операция отменена" -ForegroundColor Yellow
        return
    }

    $backup = Backup-RegistryKey -Path $path -Description "HAGS (GraphicsDrivers)"
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    try {
        Set-ItemProperty -Path $path -Name "HwSchMode" -Value $value -Type DWord -ErrorAction Stop
        Write-Log -Level "SUCCESS" -Module "Gaming" -Operation "SetHags" -Status "SUCCESS" -OriginalValue $state.Hags -NewValue "HwSchMode=$value"
        Write-Host "[OK] HAGS изменён. Перезагрузите систему вручную для применения" -ForegroundColor Green
        Write-Host "[INFO] Принудительная перезагрузка не выполняется" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "Gaming" -Operation "SetHags" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось изменить HAGS: $_" -ForegroundColor Red
    }
}

function Show-WuoGpuGuidance {
    <#
    .SYNOPSIS
        Рекомендации по вендору. Никаких драйверных твиков реестра
    #>

    param([array]$Gpus)

    if (-not $Gpus -or $Gpus.Count -eq 0) {
        Write-Host "`n[INFO] Видеокарты не обнаружены - рекомендации недоступны" -ForegroundColor Yellow
        return
    }

    Write-Host "`n[Рекомендации по производителю]" -ForegroundColor Yellow

    $vendors = @($Gpus | ForEach-Object { $_.Vendor } | Select-Object -Unique)

    foreach ($vendor in $vendors) {
        switch ($vendor) {
            "NVIDIA" {
                Write-Host "`n  NVIDIA:" -ForegroundColor Green
                Write-Host "    - Панель управления NVIDIA -> Управление параметрами 3D" -ForegroundColor White
                Write-Host "    - Режим управления электропитанием: 'Предпочтителен режим максимальной производительности' (для конкретных игр)" -ForegroundColor White
                Write-Host "    - Low Latency Mode: On/Ultra - проверяйте по замерам, эффект зависит от игры" -ForegroundColor White
                Write-Host "    - Драйвер: Game Ready или Studio с сайта nvidia.com" -ForegroundColor White
            }
            "AMD" {
                Write-Host "`n  AMD:" -ForegroundColor Red
                Write-Host "    - AMD Software: Adrenalin Edition -> Gaming -> профиль игры" -ForegroundColor White
                Write-Host "    - Radeon Anti-Lag: включение снижает задержку ввода в поддерживаемых играх" -ForegroundColor White
                Write-Host "    - Radeon Chill / FRTC: ограничение FPS снижает нагрев, но не повышает FPS" -ForegroundColor White
                Write-Host "    - Драйвер: с сайта amd.com/support" -ForegroundColor White
            }
            "Intel" {
                Write-Host "`n  Intel:" -ForegroundColor Cyan
                Write-Host "    - Intel Graphics Software / Arc Control -> профиль игры" -ForegroundColor White
                Write-Host "    - Для Arc: включите Resizable BAR в UEFI (если поддерживается платформой)" -ForegroundColor White
                Write-Host "    - Драйвер: с сайта intel.com (или через Intel Driver & Support Assistant)" -ForegroundColor White
            }
            default {
                Write-Host "`n  Неизвестный производитель:" -ForegroundColor Gray
                Write-Host "    - Обновите драйвер с сайта производителя ПК или чипа" -ForegroundColor White
            }
        }
    }

    Write-Host "`n[INFO] Программа не меняет ключи драйверов, не разгоняет GPU и не управляет напряжением" -ForegroundColor Yellow

    if ($Gpus.Count -gt 1) {
        Write-Host "`n[INFO] Обнаружено несколько GPU. Какая карта активна - зависит от приложения." -ForegroundColor Yellow
        Write-Host "       Назначение GPU для игры: Параметры -> Система -> Дисплей -> Графика" -ForegroundColor Yellow
    }
}

function Invoke-GPUOptimization {
    <#
    .SYNOPSIS
        Пункт 6 главного меню - оптимизация видеокарты
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║              ОПТИМИЗАЦИЯ ВИДЕОКАРТЫ                            ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        $gpus = @()
        if ($script:SystemInfo -and $script:SystemInfo.GPUs) { $gpus = @($script:SystemInfo.GPUs) }

        if ($gpus.Count -eq 0) {
            Write-Host "`n[INFO] Видеокарты не обнаружены (или нет доступа к WMI)" -ForegroundColor Yellow
        }
        else {
            Write-Host "`nОбнаружено адаптеров: $($gpus.Count)" -ForegroundColor Cyan
            $i = 1
            foreach ($gpu in $gpus) {
                Write-Host "  $i. $($gpu.Name)" -ForegroundColor White
                Write-Host "     Вендор: $($gpu.Vendor) | Драйвер: $($gpu.DriverVersion) | VRAM: $($gpu.AdapterRAM) ГБ" -ForegroundColor Gray
                $i++
            }
        }

        Write-Host "`n  1. Проверить HAGS (совместимость и состояние)" -ForegroundColor White
        Write-Host "  2. Включить HAGS (если поддерживается)" -ForegroundColor White
        Write-Host "  3. Отключить HAGS" -ForegroundColor White
        Write-Host "  4. Рекомендации по производителю GPU" -ForegroundColor White
        Write-Host "  5. Открыть настройки графики Windows" -ForegroundColor White
        Write-Host "  6. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Test-WuoHags | Out-Null; Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray; try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {} }
            "2" { Set-WuoHags -Enabled $true }
            "3" { Set-WuoHags -Enabled $false }
            "4" { Show-WuoGpuGuidance -Gpus $gpus; Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray; try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {} }
            "5" {
                try {
                    Start-Process "ms-settings:display-advancedgraphics" -ErrorAction Stop
                    Write-Host "[OK] Открыты параметры графики" -ForegroundColor Green
                }
                catch {
                    Write-Host "[ОШИБКА] Не удалось открыть параметры: $_" -ForegroundColor Red
                }
            }
            "6" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

function Invoke-GamingOptimization {
    <#
    .SYNOPSIS
        Пункт 2 главного меню - профиль GAMING MODE
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║              ИГРОВАЯ ОПТИМИЗАЦИЯ (GAMING MODE)                 ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    $state = Get-WuoGamingState

    Write-Host "`nТекущее состояние:" -ForegroundColor Yellow
    Write-Host "  Game Mode: $($state.GameMode)" -ForegroundColor White
    Write-Host "  Game DVR:  $($state.GameDVR)" -ForegroundColor White
    Write-Host "  HAGS:      $($state.Hags)" -ForegroundColor White

    Write-Host "`nБудут выполнены операции:" -ForegroundColor Yellow
    Write-Host "  1. Game Mode -> включение" -ForegroundColor White
    Write-Host "  2. Game DVR / фоновая запись -> отключение" -ForegroundColor White
    Write-Host "  3. Схема питания -> максимальная производительность (при наличии), фолбэк -> высокая" -ForegroundColor White
    Write-Host "  4. Визуальные эффекты -> быстродействие" -ForegroundColor White
    Write-Host "  5. Фоновые UWP-приложения -> отключение" -ForegroundColor White
    Write-Host "  6. Задачи телеметрии -> отключение (нужны права админа)" -ForegroundColor White

    Write-Host "`nЧто НЕ делается:" -ForegroundColor Cyan
    Write-Host "  - HAGS не меняется автоматически (решение за пользователем, пункт 6)" -ForegroundColor Gray
    Write-Host "  - Приоритеты MMCSS / SystemResponsiveness не правятся (эффект не доказан)" -ForegroundColor Gray
    Write-Host "  - Ключи драйверов GPU, разгон, напряжение не трогаются" -ForegroundColor Gray
    Write-Host "  - Службы безопасности и обновления не отключаются" -ForegroundColor Gray

    if (Test-WuoDryRun) {
        Write-Log -Level "INFO" -Module "Gaming" -Operation "GamingOptimization" -Status "DRYRUN" -Message "Предпросмотр без изменений"
        Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
        try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
        return
    }

    $confirm = Confirm-WuoDangerousAction -Prompt "`nПродолжить? (y/n)"
    if (-not $confirm) {
        Write-Host "[ОТМЕНА] Операция отменена" -ForegroundColor Yellow
        return
    }

    $script:CurrentProfile = "GAMING"

    Write-Host "`n[1/6] Game Mode..." -ForegroundColor Cyan
    Set-WuoGameMode -Enabled $true

    Write-Host "`n[2/6] Game DVR..." -ForegroundColor Cyan
    Set-WuoGameDVR -Enabled $false

    Write-Host "`n[3/6] Схема питания..." -ForegroundColor Cyan
    if (Get-Command Set-WuoPowerPlan -ErrorAction SilentlyContinue) {
        $ultimateGuid = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
        $plans = @(Get-WuoPowerPlan)
        if ($plans | Where-Object { $_.Guid -eq $ultimateGuid }) {
            Set-WuoPowerPlan -TemplateGuid $ultimateGuid -FriendlyName 'Максимальная производительность'
        }
        else {
            Set-WuoPowerPlan -TemplateGuid '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' -FriendlyName 'Высокая производительность' -AllowDuplicate
        }
    }
    else {
        Write-Host "[SKIP] Модуль PowerPlan недоступен" -ForegroundColor Yellow
    }

    Write-Host "`n[4/6] Визуальные эффекты..." -ForegroundColor Cyan
    if (Get-Command Set-VisualEffects -ErrorAction SilentlyContinue) { Set-VisualEffects -Mode "Performance" }
    else { Write-Host "[SKIP] Модуль Performance недоступен" -ForegroundColor Yellow }

    Write-Host "`n[5/6] Фоновые приложения..." -ForegroundColor Cyan
    if (Get-Command Disable-BackgroundApps -ErrorAction SilentlyContinue) { Disable-BackgroundApps }
    else { Write-Host "[SKIP] Модуль Performance недоступен" -ForegroundColor Yellow }

    Write-Host "`n[6/6] Задачи телеметрии..." -ForegroundColor Cyan
    if (Get-Command Optimize-TaskScheduler -ErrorAction SilentlyContinue) { Optimize-TaskScheduler }
    else { Write-Host "[SKIP] Модуль Performance недоступен" -ForegroundColor Yellow }

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Green
    Write-Host "║         ИГРОВАЯ ОПТИМИЗАЦИЯ ЗАВЕРШЕНА                          ║" -ForegroundColor Green
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Green

    Write-Host "`n[INFO] Прирост FPS не гарантируется. Замерьте результат через пункт 14" -ForegroundColor Yellow
    Write-Host "[INFO] Для оценки FPS используйте внешние игровые бенчмарки - программа их не подменяет" -ForegroundColor Yellow
    Write-Host "[INFO] Откат всех изменений: пункт 16 главного меню" -ForegroundColor Yellow

    Write-Log -Level "SUCCESS" -Module "Gaming" -Operation "GamingOptimization" -Status "SUCCESS" -Message "Профиль GAMING применён"

    Write-Host "`nНажмите любую клавишу для возврата в меню..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}
