<#
.SYNOPSIS
    Модуль управления автозагрузкой
.DESCRIPTION
    Run-ключи (HKCU/HKLM/WOW6432), папки Startup, задачи входа в систему.
    Отключение только с бэкапом, возврат через Restore.ps1
#>

function Get-WuoStartupProgram {
    <#
    .SYNOPSIS
        Полный список автозагрузки из всех штатных расположений
    #>

    $programs = @()

    # 1. Run-ключи реестра
    $runKeys = @(
        @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"; Location = "Реестр (пользователь)" },
        @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"; Location = "Реестр (все пользователи)" },
        @{ Path = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"; Location = "Реестр (32-bit, все)" },
        @{ Path = "HKCU:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"; Location = "Реестр (32-bit, пользователь)" }
    )

    foreach ($key in $runKeys) {
        if (-not (Test-Path $key.Path)) { continue }
        try {
            $item = Get-Item -Path $key.Path -ErrorAction Stop
            foreach ($name in $item.GetValueNames()) {
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                    $programs += @{
                    Name      = $name
                    Command   = [string]$item.GetValue($name, $null, 'DoNotExpandEnvironmentNames')
                    Location  = $key.Location
                    Path      = $key.Path
                    Type      = "Registry"
                    State     = "Enabled"
                    ValueKind = $item.GetValueKind($name).ToString()
                }
            }
        }
        catch {
            Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Нет доступа к $($key.Path)" -ForegroundColor Yellow
        }
    }

    # 2. Папки Startup (пользовательская и общая)
    $folders = @(
        @{ Path = [Environment]::GetFolderPath('Startup');       Location = "Папка Startup (пользователь)" },
        @{ Path = [Environment]::GetFolderPath('CommonStartup'); Location = "Папка Startup (все пользователи)" }
    )

    foreach ($folder in $folders) {
        if ([string]::IsNullOrWhiteSpace($folder.Path)) { continue }
        if (-not (Test-Path $folder.Path)) { continue }

        try {
            Get-ChildItem -Path $folder.Path -File -ErrorAction Stop |
                Where-Object { $_.Name -ne 'desktop.ini' } |
                ForEach-Object {
                    $programs += @{
                        Name     = $_.BaseName
                        Command  = $_.FullName
                        Location = $folder.Location
                        Path     = $_.FullName
                        Type     = "Folder"
                        State    = "Enabled"
                    }
                }
        }
        catch {}
    }

    # 3. Задачи планировщика с триггером входа/загрузки
    if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
        try {
            $tasks = @(Get-ScheduledTask -ErrorAction Stop)
            foreach ($task in $tasks) {
                $isLogon = $false
                foreach ($trigger in @($task.Triggers)) {
                    $className = ""
                    try { $className = $trigger.CimClass.CimClassName } catch {}
                    if ($className -like "*LogonTrigger*" -or $className -like "*BootTrigger*") {
                        $isLogon = $true
                        break
                    }
                }
                if (-not $isLogon) { continue }

                $execute = ""
                if ($task.Actions -and $task.Actions.Count -gt 0) { $execute = [string]$task.Actions[0].Execute }

                $programs += @{
                    Name     = $task.TaskName
                    Command  = $execute
                    Location = "Планировщик задач"
                    Path     = $task.TaskPath          # ВАЖНО: для Disable нужен TaskPath
                    Type     = "ScheduledTask"
                    State    = $task.State.ToString()
                }
            }
        }
        catch {
            Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Планировщик задач недоступен" -ForegroundColor Yellow
        }
    }

    return $programs
}

function Invoke-StartupManagement {
    <#
    .SYNOPSIS
        Пункт 10 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║              УПРАВЛЕНИЕ АВТОЗАГРУЗКОЙ                          ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        Write-Host "`n  1. Показать все элементы автозагрузки" -ForegroundColor White
        Write-Host "  2. Реальные метрики времени загрузки Windows" -ForegroundColor White
        Write-Host "  3. Отключить элемент (с бэкапом)" -ForegroundColor White
        Write-Host "  4. Вернуть элемент из бэкапа" -ForegroundColor White
        Write-Host "  5. Рекомендации" -ForegroundColor White
        Write-Host "  6. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Show-WuoStartupProgram }
            "2" { Show-WuoBootMetric }
            "3" { Disable-WuoStartupProgram }
            "4" { Enable-WuoStartupProgram }
            "5" { Show-WuoStartupRecommendation }
            "6" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

function Show-WuoStartupProgram {
    Write-Host "`n[INFO] Сбор элементов автозагрузки..." -ForegroundColor Cyan
    $programs = @(Get-WuoStartupProgram)

    if ($programs.Count -eq 0) {
        Write-Host "[INFO] Элементы автозагрузки не найдены" -ForegroundColor Yellow
        return
    }

    Write-Host ""
    Write-Host ("{0,-4} {1,-30} {2,-28} {3}" -f "№", "Имя", "Расположение", "Состояние") -ForegroundColor Yellow
    Write-Host ("-" * 84) -ForegroundColor Gray

    for ($i = 0; $i -lt $programs.Count; $i++) {
        $p = $programs[$i]
        $name = if ($p.Name.Length -gt 30) { $p.Name.Substring(0, 28) + ".." } else { $p.Name }
        $loc  = if ($p.Location.Length -gt 28) { $p.Location.Substring(0, 26) + ".." } else { $p.Location }
        $color = if ($p.State -eq 'Disabled') { 'Gray' } else { 'White' }
        Write-Host ("{0,-4} {1,-30} {2,-28} {3}" -f ($i + 1), $name, $loc, $p.State) -ForegroundColor $color
    }

    Write-Host "`nВсего элементов: $($programs.Count)" -ForegroundColor Cyan
    Write-Host "[INFO] RunOnce намеренно не показывается - это одноразовые задачи установки" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Show-WuoBootMetric {
    <#
    .SYNOPSIS
        Реальные данные из журнала Diagnostics-Performance (Event ID 100).
        Никаких вычисленных "на глаз" значений
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         МЕТРИКИ ЗАГРУЗКИ WINDOWS (Event ID 100)                ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    $logName = "Microsoft-Windows-Diagnostics-Performance/Operational"

    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = $logName; Id = 100 } -MaxEvents 5 -ErrorAction Stop)
    }
    catch {
        Write-Host "`n[INFO] Данные о загрузке недоступны" -ForegroundColor Yellow
        Write-Host "  Причина: журнал '$logName' отключён, пуст или нет доступа" -ForegroundColor Gray
        Write-Host "  Включить журнал (от администратора):" -ForegroundColor Gray
        Write-Host "    wevtutil sl `"$logName`" /e:true" -ForegroundColor Gray
        Write-Host "`n[INFO] Программа не подставляет выдуманные значения вместо отсутствующих данных" -ForegroundColor Yellow
        Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
        try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
        return
    }

    Write-Host ""
    Write-Host ("{0,-20} {1,12} {2,12} {3,12} {4,8}" -f "Дата загрузки", "Всего(с)", "До рабоч.стола", "Фон(с)", "Старт.прил.") -ForegroundColor Yellow
    Write-Host ("-" * 70) -ForegroundColor Gray

    foreach ($e in $events) {
        $data = @{}
        try {
            $xml = [xml]$e.ToXml()
            foreach ($node in $xml.GetElementsByTagName("Data")) {
                if ($node.Name) { $data[$node.Name] = $node.InnerText }
            }
        }
        catch { continue }

        $bootMs = 0; $mainMs = 0; $postMs = 0; $apps = "н/д"
        [void][int]::TryParse($data['BootTime'], [ref]$bootMs)
        [void][int]::TryParse($data['MainPathBootTime'], [ref]$mainMs)
        [void][int]::TryParse($data['BootPostBootTime'], [ref]$postMs)
        if ($data['BootNumStartupApps']) { $apps = $data['BootNumStartupApps'] }

        if ($bootMs -le 0) {
            Write-Host ("{0,-20} {1}" -f $e.TimeCreated.ToString("yyyy-MM-dd HH:mm"), "поля события не распознаны") -ForegroundColor Gray
            continue
        }

        Write-Host ("{0,-20} {1,12} {2,12} {3,12} {4,8}" -f `
            $e.TimeCreated.ToString("yyyy-MM-dd HH:mm"),
            [math]::Round($bootMs / 1000, 1),
            [math]::Round($mainMs / 1000, 1),
            [math]::Round($postMs / 1000, 1),
            $apps) -ForegroundColor White
    }

    Write-Host "`n[Пояснение]" -ForegroundColor Cyan
    Write-Host "  Всего          - полное время загрузки (BootTime)" -ForegroundColor Gray
    Write-Host "  До рабоч.стола - MainPathBootTime" -ForegroundColor Gray
    Write-Host "  Фон            - BootPostBootTime (догрузка фоновых служб)" -ForegroundColor Gray
    Write-Host "  Старт.прил.    - число приложений автозагрузки в том запуске" -ForegroundColor Gray
    Write-Host "`n[INFO] Значения берутся из журнала Windows как есть, без пересчёта и оценок" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Disable-WuoStartupProgram {
    if (-not (Test-AdminRequired)) { return }
    $programs = @(Get-WuoStartupProgram)
    if ($programs.Count -eq 0) {
        Write-Host "[INFO] Элементы автозагрузки не найдены" -ForegroundColor Yellow
        return
    }

    Write-Host "`nЭлементы автозагрузки:" -ForegroundColor Yellow
    for ($i = 0; $i -lt $programs.Count; $i++) {
        Write-Host "  $($i + 1). $($programs[$i].Name) [$($programs[$i].Location)] ($($programs[$i].State))" -ForegroundColor White
    }

    $choice = Read-Host "`nНомер для отключения (0 - отмена)"
    $index = 0
    if (-not [int]::TryParse($choice, [ref]$index)) { Write-Host "[ОШИБКА] Нужно число" -ForegroundColor Red; return }
    if ($index -eq 0) { return }
    if ($index -lt 1 -or $index -gt $programs.Count) { Write-Host "[ОШИБКА] Неверный номер" -ForegroundColor Red; return }

    $program = $programs[$index - 1]

    if ($program.State -eq 'Disabled') {
        Write-Host "[SKIP] Элемент уже отключён" -ForegroundColor Gray
        return
    }

    Write-Host "`nЭлемент: $($program.Name)" -ForegroundColor Cyan
    Write-Host "Команда: $($program.Command)" -ForegroundColor Gray

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "Отключить? (y/n)"
    if (-not $confirm) { return }

    # Имя файла в бэкапе вычисляем ДО его создания и сохраняем в копию:
    # при коллизии Move-Item переименует файл, и откат иначе его не найдёт
    $folderBackupPath = $null
    if ($program.Type -eq 'Folder') {
        $backupFolder = Join-Path $script:BackupsPath "startup_disabled"
        if (-not (Test-Path $backupFolder)) { New-Item -ItemType Directory -Path $backupFolder -Force | Out-Null }
        $fileName = [System.IO.Path]::GetFileName($program.Path)
        $folderBackupPath = Join-Path $backupFolder $fileName
        if (Test-Path $folderBackupPath) {
            $folderBackupPath = Join-Path $backupFolder ("{0}_{1}{2}" -f [System.IO.Path]::GetFileNameWithoutExtension($fileName), (Get-Date -Format 'yyyyMMdd_HHmmss_fff'), [System.IO.Path]::GetExtension($fileName))
        }
    }

    # Бэкап обязателен
    $backupData = @{
        Name           = $program.Name
        Command        = $program.Command
        Location       = $program.Location
        Path           = $program.Path
        Type           = $program.Type
        ValueKind      = if ($program.PSObject.Properties.Name -contains 'ValueKind') { $program.ValueKind } else { 'String' }
        BackupFileName = if ($folderBackupPath) { [System.IO.Path]::GetFileName($folderBackupPath) } else { '' }
    }
    $backup = New-Backup -Category "startup" -Description "Автозагрузка: $($program.Name)" -Data $backupData
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    try {
        switch ($program.Type) {
            "Registry" {
                Remove-ItemProperty -Path $program.Path -Name $program.Name -Force -ErrorAction Stop
                Write-Host "[OK] Удалено из автозагрузки: $($program.Name)" -ForegroundColor Green
            }
            "Folder" {
                Move-Item -Path $program.Path -Destination $folderBackupPath -Force -ErrorAction Stop
                Write-Host "[OK] Файл перемещён в бэкап: $($program.Name)" -ForegroundColor Green
            }
            "ScheduledTask" {
                # TaskPath обязателен, иначе задача в подпапке не найдётся
                Disable-ScheduledTask -TaskPath $program.Path -TaskName $program.Name -ErrorAction Stop | Out-Null
                Write-Host "[OK] Задача отключена: $($program.Name)" -ForegroundColor Green
            }
        }

        Write-Log -Level "SUCCESS" -Module "Startup" -Operation "DisableStartup" -Status "SUCCESS" -Message $program.Name -OriginalValue "Enabled" -NewValue "Disabled"
        Write-Host "[INFO] Откат: пункт 4 этого меню" -ForegroundColor Yellow
    }
    catch {
        Write-Log -Level "ERROR" -Module "Startup" -Operation "DisableStartup" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось отключить: $_" -ForegroundColor Red
        Write-Host "[INFO] Бэкап сохранён: $backup" -ForegroundColor Yellow
    }
}

function Enable-WuoStartupProgram {
    if (-not (Test-AdminRequired)) { return }
    $backups = @(Get-BackupList -Category "startup")
    if ($backups.Count -eq 0) {
        Write-Host "`n[INFO] Бэкапов автозагрузки нет" -ForegroundColor Yellow
        return
    }

    Write-Host "`nДоступные бэкапы:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $backups.Count; $i++) {
        Write-Host "  $($i + 1). $($backups[$i].Description) [$($backups[$i].Timestamp)]" -ForegroundColor White
    }

    $choice = Read-Host "`nНомер для возврата (0 - отмена)"
    $index = 0
    if (-not [int]::TryParse($choice, [ref]$index)) { Write-Host "[ОШИБКА] Нужно число" -ForegroundColor Red; return }
    if ($index -eq 0) { return }
    if ($index -lt 1 -or $index -gt $backups.Count) { Write-Host "[ОШИБКА] Неверный номер" -ForegroundColor Red; return }

    if (Test-WuoDryRun) { return }

    # Логику возврата реализует Restore.ps1 (единая точка отката)
    Restore-FromBackup -BackupPath $backups[$index - 1].FilePath | Out-Null
}

function Show-WuoStartupRecommendation {
    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         РЕКОМЕНДАЦИИ ПО АВТОЗАГРУЗКЕ                           ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    $programs = @(Get-WuoStartupProgram)

    # Эвристика только для подсказки, решение принимает пользователь
    $keepPatterns = @("SecurityHealth", "Defender", "Realtek", "NVIDIA", "AMD", "Intel", "Synaptics", "ELAN", "Audio", "Antivirus", "Kaspersky", "ESET", "Avast")

    $keep = @()
    $review = @()

    foreach ($p in $programs) {
        $matched = $false
        foreach ($pattern in $keepPatterns) {
            if ($p.Name -like "*$pattern*" -or $p.Command -like "*$pattern*") { $matched = $true; break }
        }
        if ($matched) { $keep += $p } else { $review += $p }
    }

    Write-Host "`n[Похоже на драйверы/безопасность - лучше оставить] ($($keep.Count))" -ForegroundColor Green
    foreach ($p in $keep) { Write-Host "  - $($p.Name)" -ForegroundColor White }

    Write-Host "`n[Стоит рассмотреть отключение, если не пользуетесь постоянно] ($($review.Count))" -ForegroundColor Yellow
    foreach ($p in $review) { Write-Host "  - $($p.Name) [$($p.Location)]" -ForegroundColor White }

    Write-Host "`n[Как решать]" -ForegroundColor Cyan
    Write-Host "  - Лаунчеры игр, мессенджеры, обновлялки - можно запускать вручную" -ForegroundColor White
    Write-Host "  - Компоненты драйверов (звук, тачпад, GPU) и антивирус - оставить" -ForegroundColor White
    Write-Host "  - Облачные клиенты - отключайте только если синхронизация не нужна постоянно" -ForegroundColor White
    Write-Host "`n[INFO] Это подсказка по именам, а не точный анализ. Программа ничего не отключает сама" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

