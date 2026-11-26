<#
.SYNOPSIS
    Модуль настроек программы
.DESCRIPTION
    Просмотр и изменение config/settings.json с валидацией, атомарной записью
    и сохранением истории конфигов. Неиспользуемые флаги помечены явно
#>

function Get-WuoDefaultConfig {
    return [pscustomobject]@{
        version      = "1.1.0"
        language     = "ru-RU"
        updateServer = ""
        backup       = [pscustomobject]@{ enabled = $true; maxBackups = 10; compressBackups = $false }
        logging      = [pscustomobject]@{ enabled = $true; maxLogSizeMB = 10; logLevel = "INFO"; rotationEnabled = $true }
        safety       = [pscustomObject]@{
            requireAdminForSystemChanges = $true
            confirmDangerousOperations   = $true
            dryRunMode                   = $false
            createRestorePoint           = $true
        }
        profiles     = [pscustomobject]@{
            safe   = [pscustomobject]@{ visualEffects = "adjust"; backgroundApps = "disable"; startupApps = "analyze"; gameMode = "check"; powerPlan = "balanced" }
            gaming = [pscustomobject]@{ visualEffects = "minimal"; backgroundApps = "disable"; startupApps = "minimize"; gameMode = "enable"; gameDVR = "disable"; powerPlan = "highPerformance" }
        }
        modules      = [pscustomobject]@{
            systemInfo  = [pscustomobject]@{ enabled = $true }
            performance = [pscustomobject]@{ enabled = $true }
            gaming      = [pscustomobject]@{ enabled = $true }
            services    = [pscustomobject]@{ enabled = $true }
            network     = [pscustomobject]@{ enabled = $true }
            privacy     = [pscustomobject]@{ enabled = $true }
            cleanup     = [pscustomobject]@{ enabled = $true }
            powerPlan   = [pscustomobject]@{ enabled = $true }
            storage     = [pscustomobject]@{ enabled = $true }
            startup     = [pscustomobject]@{ enabled = $true }
            restore     = [pscustomobject]@{ enabled = $true }
            benchmark   = [pscustomobject]@{ enabled = $true }
            update      = [pscustomobject]@{ enabled = $true }
            logging     = [pscustomobject]@{ enabled = $true }
            settings    = [pscustomobject]@{ enabled = $true }
        }
    }
}

function Save-WuoConfig {
    <#
    .SYNOPSIS
        Атомарная запись конфига: временный файл + замена, предыдущая версия сохраняется
    #>

    $configPath = Join-Path $script:RootPath "config\settings.json"
    $configDir = Split-Path $configPath -Parent

    try {
        if (-not (Test-Path $configDir)) { New-Item -ItemType Directory -Path $configDir -Force | Out-Null }

        # История конфигов
        if (Test-Path $configPath) {
            $historyDir = Join-Path $script:BackupsPath "config_history"
            if (-not (Test-Path $historyDir)) { New-Item -ItemType Directory -Path $historyDir -Force | Out-Null }
            Copy-Item -LiteralPath $configPath -Destination (Join-Path $historyDir ("settings_{0}.json" -f (Get-Date -Format "yyyyMMdd_HHmmss_fff"))) -Force -ErrorAction SilentlyContinue

            $old = @(Get-ChildItem -Path $historyDir -Filter "settings_*.json" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
            if ($old.Count -gt 20) { $old | Select-Object -Skip 20 | ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue } }
        }

        $tempPath = "$configPath.tmp"
        $script:Config | ConvertTo-Json -Depth 12 | Out-File -FilePath $tempPath -Encoding UTF8 -ErrorAction Stop

        # Проверяем, что получился валидный JSON, прежде чем заменять рабочий файл
        $null = Get-Content $tempPath -Raw -Encoding UTF8 | ConvertFrom-Json

        Move-Item -LiteralPath $tempPath -Destination $configPath -Force -ErrorAction Stop

        Write-Host "[OK] Настройки сохранены" -ForegroundColor Green
        Write-Log -Level "SUCCESS" -Module "Settings" -Operation "SaveConfig" -Status "SUCCESS"
        return $true
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось сохранить настройки: $_" -ForegroundColor Red
        if (Test-Path "$configPath.tmp") { Remove-Item "$configPath.tmp" -Force -ErrorAction SilentlyContinue }
        return $false
    }
}

function Initialize-WuoConfig {
    $need = @("version", "backup", "logging", "safety", "profiles", "modules")
    if ($script:Config -and $script:Config.PSObject.Properties.Name) {
        $missing = @($need | Where-Object { $script:Config.PSObject.Properties.Name -notcontains $_ })
        if ($missing.Count -eq 0) { return $true }
    }

    Write-Host "`n[INFO] Конфигурация не загружена или неполная" -ForegroundColor Yellow
    $confirm = Read-Host "Создать конфигурацию по умолчанию? (y/n)"
    if ($confirm -ne 'y') { return $false }

    $script:Config = Get-WuoDefaultConfig
    return (Save-WuoConfig)
}

function Read-WuoIntSetting {
    param([string]$Prompt, [int]$Min, [int]$Max, [int]$Current)

    Write-Host "$Prompt (текущее: $Current, допустимо $Min-$Max)" -ForegroundColor White
    # $input - автоматическая переменная PowerShell, её нельзя использовать под ввод
    $answer = Read-Host "Новое значение (Enter - оставить)"

    if ([string]::IsNullOrWhiteSpace($answer)) { return $Current }

    $value = 0
    if (-not [int]::TryParse($answer, [ref]$value)) {
        Write-Host "[ОШИБКА] Нужно целое число, значение не изменено" -ForegroundColor Red
        return $Current
    }
    if ($value -lt $Min -or $value -gt $Max) {
        Write-Host "[ОШИБКА] Вне диапазона $Min-$Max, значение не изменено" -ForegroundColor Red
        return $Current
    }
    return $value
}

function Show-WuoSetting {
    Write-WuoBanner -Title "ТЕКУЩИЕ НАСТРОЙКИ" -LeadingNewLine

    if (-not $script:Config) {
        Write-Host "`n[ОШИБКА] Конфигурация не загружена" -ForegroundColor Red
        return
    }

    $c = $script:Config
    $server = if ([string]::IsNullOrWhiteSpace($c.updateServer)) { "не настроен" } else { $c.updateServer }

    Write-Host "`n[Основные]" -ForegroundColor Yellow
    Write-Host "  Версия конфига:    $($c.version)" -ForegroundColor White
    Write-Host "  Язык:              $($c.language)" -ForegroundColor White
    Write-Host "  Сервер обновлений: $server" -ForegroundColor White

    Write-Host "`n[Логирование]" -ForegroundColor Yellow
    Write-Host "  Включено:          $($c.logging.enabled)" -ForegroundColor White
    Write-Host "  Уровень:           $($c.logging.logLevel)" -ForegroundColor White
    Write-Host "  Макс. размер, МБ:  $($c.logging.maxLogSizeMB)" -ForegroundColor White
    Write-Host "  Ротация:           $($c.logging.rotationEnabled)" -ForegroundColor White

    Write-Host "`n[Резервные копии]" -ForegroundColor Yellow
    Write-Host "  Включено:          $($c.backup.enabled)" -ForegroundColor White
    Write-Host "  Макс. копий:       $($c.backup.maxBackups)" -ForegroundColor White
    Write-Host "  Сжатие:            $($c.backup.compressBackups)" -ForegroundColor White

    Write-Host "`n[Безопасность]" -ForegroundColor Yellow
    Write-Host "  Права админа:      обязательны для системных изменений (не отключается)" -ForegroundColor White
    Write-Host "  Подтверждения:     $($c.safety.confirmDangerousOperations)" -ForegroundColor White
    Write-Host "  Dry Run:           $($c.safety.dryRunMode)" -ForegroundColor White
    Write-Host "  Точка восстановл.: $($c.safety.createRestorePoint)  [один раз за сеанс перед первым изменением]" -ForegroundColor White

    Write-Host "`n[Профили]" -ForegroundColor Yellow
    if ($c.profiles) {
        foreach ($p in $c.profiles.PSObject.Properties) {
            $parts = @()
            foreach ($kv in $p.Value.PSObject.Properties) { $parts += "$($kv.Name)=$($kv.Value)" }
            Write-Host ("  {0,-8} {1}" -f $p.Name, ($parts -join ", ")) -ForegroundColor White
        }
    }
    else {
        Write-Host "  В конфиге не заданы" -ForegroundColor Gray
    }

    Write-Host "`n[Модули]" -ForegroundColor Yellow
    if ($c.modules) {
        $enabled = @()
        $disabled = @()
        foreach ($m in $c.modules.PSObject.Properties) {
            if ($m.Value.enabled -eq $false) { $disabled += $m.Name } else { $enabled += $m.Name }
        }
        Write-Host "  Включены:  $($enabled -join ', ')" -ForegroundColor White
        if ($disabled.Count -gt 0) {
            Write-Host "  Отключены: $($disabled -join ', ')" -ForegroundColor Yellow
            Write-Host "  [INFO] Отключённые модули не загружаются (пункт 18 → Модули), перезапуск обязателен" -ForegroundColor Gray
        }
    }
    else {
        Write-Host "  В конфиге не заданы" -ForegroundColor Gray
    }

    Write-Host "`n[INFO] Отключённые бэкапы блокируют любые изменения - модули требуют успешный бэкап" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Set-WuoUpdateServerSetting {
    if (-not (Initialize-WuoConfig)) { return }

    Write-Host "`n[INFO] Сервер обновлений" -ForegroundColor Cyan
    Write-Host "Текущий: $(if ($script:Config.updateServer) { $script:Config.updateServer } else { 'не настроен' })" -ForegroundColor White
    Write-Host "Требования: HTTPS, ваш доверенный сервер, файл version.json с полями version/url/sha256" -ForegroundColor Gray

    $answer = Read-Host "Адрес (Enter - очистить, 0 - отмена)"
    if ($answer -eq '0') { return }

    if ([string]::IsNullOrWhiteSpace($answer)) {
        $script:Config.updateServer = ""
        Save-WuoConfig | Out-Null
        return
    }

    $uri = $null
    if (-not [System.Uri]::TryCreate($answer.Trim(), [System.UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne "https") {
        Write-Host "[ОШИБКА] Нужен корректный абсолютный адрес HTTPS" -ForegroundColor Red
        return
    }

    $script:Config.updateServer = $answer.Trim()
    Save-WuoConfig | Out-Null
}

function Set-WuoLoggingSetting {
    if (-not (Initialize-WuoConfig)) { return }

    Write-Host "`n[Логирование]" -ForegroundColor Cyan
    Write-Host "  1. Включено: $($script:Config.logging.enabled)" -ForegroundColor White
    Write-Host "  2. Уровень: $($script:Config.logging.logLevel)" -ForegroundColor White
    Write-Host "  3. Макс. размер файла, МБ: $($script:Config.logging.maxLogSizeMB)" -ForegroundColor White
    Write-Host "  4. Ротация: $($script:Config.logging.rotationEnabled)" -ForegroundColor White
    Write-Host "  0. Назад" -ForegroundColor Gray

    $choice = Read-Host "`nЧто изменить"

    switch ($choice) {
        "1" { $script:Config.logging.enabled = -not $script:Config.logging.enabled }
        "2" {
            Write-Host "Допустимые уровни: INFO, WARNING, ERROR, SUCCESS" -ForegroundColor Gray
            $lvl = (Read-Host "Уровень (Enter - оставить)").ToUpper().Trim()
            if ([string]::IsNullOrWhiteSpace($lvl)) { return }
            if ($lvl -notin @("INFO", "WARNING", "ERROR", "SUCCESS")) {
                Write-Host "[ОШИБКА] Неизвестный уровень" -ForegroundColor Red
                return
            }
            $script:Config.logging.logLevel = $lvl
        }
        "3" { $script:Config.logging.maxLogSizeMB = Read-WuoIntSetting -Prompt "Макс. размер лога" -Min 1 -Max 200 -Current $script:Config.logging.maxLogSizeMB }
        "4" { $script:Config.logging.rotationEnabled = -not $script:Config.logging.rotationEnabled }
        default { return }
    }

    Save-WuoConfig | Out-Null
}

function Set-WuoBackupSetting {
    if (-not (Initialize-WuoConfig)) { return }

    Write-Host "`n[Резервные копии]" -ForegroundColor Cyan
    Write-Host "  1. Включено: $($script:Config.backup.enabled)" -ForegroundColor White
    Write-Host "  2. Макс. копий на категорию: $($script:Config.backup.maxBackups)" -ForegroundColor White
    Write-Host "  3. Сжимать бэкапы в ZIP: $($script:Config.backup.compressBackups)" -ForegroundColor White
    Write-Host "  0. Назад" -ForegroundColor Gray

    $choice = Read-Host "`nЧто изменить"

    switch ($choice) {
        "1" {
            if ($script:Config.backup.enabled) {
                Write-Host "[WARNING] Отключение бэкапов заблокирует все изменяющие операции" -ForegroundColor Yellow
                $c = Read-Host "Точно отключить? (y/n)"
                if ($c -ne 'y') { return }
            }
            $script:Config.backup.enabled = -not $script:Config.backup.enabled
        }
        "2" { $script:Config.backup.maxBackups = Read-WuoIntSetting -Prompt "Макс. копий" -Min 1 -Max 200 -Current $script:Config.backup.maxBackups }
        "3" { $script:Config.backup.compressBackups = -not $script:Config.backup.compressBackups }
        default { return }
    }

    Save-WuoConfig | Out-Null
}

function Set-WuoSafetySetting {
    if (-not (Initialize-WuoConfig)) { return }

    Write-Host "`n[Безопасность]" -ForegroundColor Cyan
    Write-Host "  1. Dry Run (предпросмотр без изменений): $($script:Config.safety.dryRunMode)" -ForegroundColor White
    Write-Host "  2. Подтверждать опасные операции: $($script:Config.safety.confirmDangerousOperations)" -ForegroundColor White
    Write-Host "  3. Точка восстановления перед изменениями: $($script:Config.safety.createRestorePoint)" -ForegroundColor White
    Write-Host "  0. Назад" -ForegroundColor Gray
    Write-Host "[INFO] Права администратора для системных изменений обязательны и не отключаются" -ForegroundColor Gray

    $choice = Read-Host "`nЧто изменить"

    switch ($choice) {
        "1" {
            $script:Config.safety.dryRunMode = -not $script:Config.safety.dryRunMode
            if ($script:Config.safety.dryRunMode) {
                Write-Host "[INFO] Dry Run включён: изменения применяться не будут" -ForegroundColor Yellow
            }
        }
        "2" {
            if ($script:Config.safety.confirmDangerousOperations) {
                Write-Host "[WARNING] Отключение подтверждений повышает риск случайных изменений" -ForegroundColor Yellow
                $c = Confirm-WuoDangerousAction -Prompt "Точно отключить? (y/n)"
                if (-not $c) { return }
            }
            $script:Config.safety.confirmDangerousOperations = -not $script:Config.safety.confirmDangerousOperations
        }
        "3" {
            $script:Config.safety.createRestorePoint = -not $script:Config.safety.createRestorePoint
            if ($script:Config.safety.createRestorePoint) {
                Write-Host "[INFO] Точка будет создана один раз за сеанс перед первым изменением" -ForegroundColor Yellow
            }
        }
        default { return }
    }

    Save-WuoConfig | Out-Null
}

function Reset-WuoSetting {
    Write-Host "`n[WARNING] Сброс настроек к значениям по умолчанию" -ForegroundColor Yellow
    Write-Host "Бэкапы, логи и отчёты не удаляются. Текущий конфиг сохранится в backups/config_history." -ForegroundColor Gray

    $confirm = Read-Host "Продолжить? (y/n)"
    if ($confirm -ne 'y') { return }

    $script:Config = Get-WuoDefaultConfig
    if (Save-WuoConfig) {
        Write-Host "[OK] Настройки сброшены (все секции, включая profiles и modules, восстановлены)" -ForegroundColor Green
    }
}

function Set-WuoModulesSetting {
    <#
    .SYNOPSIS
        Включение/отключение модулей. Изменения вступают в силу после перезапуска программы
    #>

    if (-not (Initialize-WuoConfig)) { return }
    if (-not $script:Config.modules) {
        Write-Host "[ОШИБКА] Секция modules в конфиге отсутствует" -ForegroundColor Red
        return
    }

    $mandatory = @("logging", "restore", "systemInfo")

    while ($true) {
        Write-WuoBanner -Title "МОДУЛИ" -LeadingNewLine
        Write-Host "`n  №   Модуль           Статус" -ForegroundColor Yellow

        $props = @($script:Config.modules.PSObject.Properties | Where-Object { $null -ne $_.Value })
        if ($props.Count -eq 0) {
            Write-Host "[ОШИБКА] Секция modules пуста - сбросьте настройки пунктом 6" -ForegroundColor Red
            return
        }
        for ($i = 0; $i -lt $props.Count; $i++) {
            $p = $props[$i]
            $on = -not ($p.Value.PSObject.Properties['enabled'] -and $p.Value.enabled -eq $false)
            $state = if ($on) { "включён" } else { "ОТКЛЮЧЁН" }
            $note = if ($mandatory -contains $p.Name) { " (обязательный)" } else { "" }
            $color = if ($on) { "White" } else { "Yellow" }
            Write-Host ("  {0,2}. {1,-16} {2}{3}" -f ($i + 1), $p.Name, $state, $note) -ForegroundColor $color
        }

        Write-Host "`n  0. Назад" -ForegroundColor Gray
        $choice = Read-Host "`nКакой модуль переключить"

        if ($choice -eq '0') { return }
        $n = 0
        if (-not [int]::TryParse($choice, [ref]$n) -or $n -lt 1 -or $n -gt $props.Count) {
            Write-Host "[ОШИБКА] Неверный номер" -ForegroundColor Red
            Start-Sleep -Seconds 1
            continue
        }

        $p = $props[$n - 1]
        if ($mandatory -contains $p.Name) {
            Write-Host "[ОШИБКА] Модуль $($p.Name) обязателен для работы программы" -ForegroundColor Red
            Start-Sleep -Seconds 1
            continue
        }

        $current = -not ($p.Value.PSObject.Properties['enabled'] -and $p.Value.enabled -eq $false)
        $p.Value.enabled = -not $current
        Save-WuoConfig | Out-Null
        Write-Host "[INFO] Изменение вступит в силу после перезапуска программы" -ForegroundColor Yellow
    }
}

function Invoke-Settings {
    <#
    .SYNOPSIS
        Пункт 18 главного меню
    #>

    while ($true) {
        Write-WuoBanner -Title "НАСТРОЙКИ ПРОГРАММЫ" -LeadingNewLine

        $dry = if ($script:Config -and $script:Config.safety.dryRunMode) { " [DRY RUN АКТИВЕН]" } else { "" }
        Write-Host "`nКонфиг: config\settings.json$dry" -ForegroundColor Gray

        Write-Host "`n  1. Показать текущие настройки" -ForegroundColor White
        Write-Host "  2. Сервер обновлений" -ForegroundColor White
        Write-Host "  3. Логирование" -ForegroundColor White
        Write-Host "  4. Резервные копии" -ForegroundColor White
        Write-Host "  5. Безопасность / Dry Run" -ForegroundColor White
        Write-Host "  6. Сброс к значениям по умолчанию" -ForegroundColor White
        Write-Host "  7. Модули (включение/отключение)" -ForegroundColor White
        Write-Host "  8. Открыть папку программы" -ForegroundColor White
        Write-Host "  0. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Show-WuoSetting }
            "2" { Set-WuoUpdateServerSetting }
            "3" { Set-WuoLoggingSetting }
            "4" { Set-WuoBackupSetting }
            "5" { Set-WuoSafetySetting }
            "6" { Reset-WuoSetting }
            "7" { Set-WuoModulesSetting }
            "8" { try { Start-Process explorer.exe -ArgumentList "`"$script:RootPath`"" } catch { Write-Host "[ОШИБКА] $_" -ForegroundColor Red } }
            "0" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

