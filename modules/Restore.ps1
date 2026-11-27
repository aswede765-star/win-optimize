<#
.SYNOPSIS
    Модуль резервного копирования и восстановления
.DESCRIPTION
    Создание бэкапов реестра/служб/питания/сети/автозагрузки и откат изменений
#>

function Clear-WuoOldBackups {
    <#
    .SYNOPSIS
        Очистка старых резервных копий и истории конфигов
    .DESCRIPTION
        Работает только с backups\ и backups\config_history\.
        Всегда запрашивает подтверждение (кроме -Force) и считает реально
        освобождённое место. Никогда не трогает logs\ и reports\.
    #>

    param(
        [Parameter(Mandatory=$true)]
        [ValidateSet('All','OlderThanDays','KeepLast')]
        [string]$Mode,

        [ValidateRange(1, 3650)]
        [int]$Days = 30,
        [ValidateRange(1, 200)]
        [int]$Keep = 5,
        [switch]$Force
    )

    if (-not (Test-AdminRequired)) { return $false }
    if (-not $script:BackupsPath) { Initialize-Restore }
    if (-not (Test-Path -LiteralPath $script:BackupsPath)) {
        Write-Host '[INFO] Папка бэкапов отсутствует' -ForegroundColor Gray
        return $false
    }

    if (-not $Force) {
        $confirm = Confirm-WuoDangerousAction -Prompt 'Удалить выбранные сохранения? (y/n)'
        if (-not $confirm) {
            Write-Host '[ОТМЕНА] Сохранения не тронуты' -ForegroundColor Yellow
            return $false
        }
    }

    $all = @()
    $all += @(Get-ChildItem -LiteralPath $script:BackupsPath -File -ErrorAction SilentlyContinue |
              Where-Object { $_.Extension -in @('.json', '.zip') -and $_.Name -notlike '*.tmp.zip' })
    $historyDir = Join-Path $script:BackupsPath 'config_history'
    if (Test-Path -LiteralPath $historyDir) {
        $all += @(Get-ChildItem -LiteralPath $historyDir -File -Filter 'settings_*.json' -ErrorAction SilentlyContinue)
    }

    if ($all.Count -eq 0) {
        Write-Host '[INFO] Удалять нечего - сохранений нет' -ForegroundColor Gray
        return $false
    }

    $targets = @()
    if ($Mode -eq 'All') {
        $targets = $all
    }
    elseif ($Mode -eq 'OlderThanDays') {
        $cutoff = (Get-Date).AddDays(-$Days)
        $targets = @($all | Where-Object { $_.LastWriteTime -lt $cutoff })
    }
    else {
        $groups = @{}
        foreach ($f in $all) {
            $category = if ($f.DirectoryName -eq $historyDir) { 'config' } else { ($f.Name -split '_')[0] }
            if (-not $groups.ContainsKey($category)) { $groups[$category] = @() }
            $groups[$category] += $f
        }
        foreach ($category in $groups.Keys) {
            $sorted = @($groups[$category] | Sort-Object LastWriteTime -Descending)
            if ($sorted.Count -gt $Keep) { $targets += @($sorted | Select-Object -Skip $Keep) }
        }
    }

    if ($targets.Count -eq 0) {
        Write-Host '[INFO] Под удаление не попало ни одного файла' -ForegroundColor Gray
        return $false
    }

    $bytes = [long]0
    $deleted = 0
    $failed = 0
    foreach ($f in $targets) {
        try {
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
            $bytes += [long]$f.Length
            $deleted++
        }
        catch { $failed++ }
    }

    $freed = [math]::Round($bytes / 1MB, 2)
    $status = if ($failed -gt 0) { 'PARTIAL' } else { 'SUCCESS' }
    $color = if ($failed -gt 0) { 'Yellow' } else { 'Green' }
    Write-Host "[$status] Удалено сохранений: $deleted | Ошибок: $failed | Освобождено: $freed МБ" -ForegroundColor $color
    Write-Log -Level $(if ($failed -gt 0) { 'WARNING' } else { 'SUCCESS' }) -Module "Restore" -Operation "ClearBackups" -Status $status -Message ("{0}: удалено {1}, ошибок {2}, освобождено {3} МБ" -f $Mode, $deleted, $failed, $freed)

    # Пустые подпапки истории конфигов тоже убираем
    if (Test-Path -LiteralPath $historyDir) {
        $rest = @(Get-ChildItem -LiteralPath $historyDir -File -Force -ErrorAction SilentlyContinue)
        if ($rest.Count -eq 0) { Remove-Item -LiteralPath $historyDir -Force -ErrorAction SilentlyContinue }
    }

    return @{ Deleted = $deleted; Failed = $failed; FreedMB = $freed }
}

function Initialize-Restore {
    $backupsPath = Join-Path $script:RootPath "backups"
    if (-not (Test-Path $backupsPath)) {
        New-Item -ItemType Directory -Path $backupsPath -Force | Out-Null
    }

    $script:BackupsPath = $backupsPath
    Write-Host "[OK] Система восстановления инициализирована" -ForegroundColor Green
}

function New-WuoRestorePoint {
    <#
    .SYNOPSIS
        Создаёт точку восстановления один раз за сеанс перед первым изменяющим действием.
        Отсутствие защитной точки не блокирует работу - показывается предупреждение
    #>

    param([string]$Reason = "Оптимизация")

    if ($script:RestorePointAttempted) { return $false }
    $script:RestorePointAttempted = $true

    $enabled = $false
    if ($script:Config -and $script:Config.safety -and $script:Config.safety.createRestorePoint) {
        $enabled = $true
    }
    if (-not $enabled) { return $false }

    if (-not $script:IsAdmin) {
        Write-Host "[WARNING] Точка восстановления требует прав администратора - пропущена" -ForegroundColor Yellow
        return $false
    }

    if ($script:Config.safety.dryRunMode) {
        Write-Host "[DRY RUN] Точка восстановления не создаётся" -ForegroundColor Yellow
        return $false
    }

    if (-not (Get-Command Checkpoint-Computer -ErrorAction SilentlyContinue)) {
        Write-Host "[WARNING] Командлет Checkpoint-Computer недоступен - точка не создана" -ForegroundColor Yellow
        return $false
    }

    Write-Host "`n[INFO] Создание точки восстановления..." -ForegroundColor Cyan
    try {
        Checkpoint-Computer -Description ("WUO: " + $Reason) -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
        $script:RestorePointCreated = $true
        Write-Host "[OK] Точка восстановления создана" -ForegroundColor Green
        Write-Log -Level "SUCCESS" -Module "Restore" -Operation "RestorePoint" -Status "SUCCESS" -Message $Reason
        return $true
    }
    catch {
        # Windows ограничивает создание точек одним разом в 24 часа и требует
        # включённой защиты системы. Это не должно останавливать оптимизацию
        Write-Host "[WARNING] Точка восстановления не создана: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "[INFO] Проверьте защиту системы или попробуйте позже (лимит Windows - 1 точка в 24 часа)" -ForegroundColor Gray
        Write-Log -Level "WARNING" -Module "Restore" -Operation "RestorePoint" -Status "FAILED" -Message $_.Exception.Message
        return $false
    }
}

function Read-WuoBackup {
    <#
    .SYNOPSIS
        Читает бэкап из .json или из сжатого .zip
    #>

    param([Parameter(Mandatory=$true)][string]$Path)

    if ([System.IO.Path]::GetExtension($Path).ToLower() -ne '.zip') {
        return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $entry = @($zip.Entries | Where-Object { $_.Name -like '*.json' })[0]
        if (-not $entry) { throw "В архиве бэкапа нет JSON-файла" }
        $reader = New-Object System.IO.StreamReader($entry.Open())
        try { $json = $reader.ReadToEnd() }
        finally { $reader.Dispose() }
    }
    finally { $zip.Dispose() }

    return ($json | ConvertFrom-Json)
}

function New-Backup {
    <#
    .SYNOPSIS
        Создание резервной копии в JSON
    #>

    param(
        [Parameter(Mandatory=$true)]
        [ValidateSet("registry", "services", "power", "network", "startup", "system")]
        [string]$Category,

        [Parameter(Mandatory=$true)]
        [string]$Description,

        [Parameter(Mandatory=$true)]
        [object]$Data
    )

    # Отключённые бэкапы блокируют любые изменения: модули требуют успешный бэкап
    if ($script:Config -and $script:Config.backup -and $script:Config.backup.enabled -eq $false) {
        Write-Host "[ОШИБКА] Бэкапы отключены в настройках - изменение отменено" -ForegroundColor Red
        return $null
    }

    if (-not $script:BackupsPath) { Initialize-Restore }

    try {
        # Миллисекунды + PID в имени: параллельные экземпляры теста не перезаписывают
        # и не удаляют чужие бэкапы
        $timestamp = Get-Date -Format "yyyyMMdd_HHmmss_fff"
        $backupFileName = "${Category}_${timestamp}_$PID.json"
        $backupPath = Join-Path $script:BackupsPath $backupFileName

        $backupData = @{
            Timestamp   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
            Category    = $Category
            Description = $Description
            Data        = $Data
            Version     = $script:Version
        }

        $backupData | ConvertTo-Json -Depth 10 | Out-File -FilePath $backupPath -Encoding UTF8 -ErrorAction Stop

        if (-not (Test-Path $backupPath)) { throw "Файл бэкапа не создан" }
        $null = Read-WuoBackup -Path $backupPath

        # Сжатие по флагу backup.compressBackups. Архив содержит тот же JSON,
        # откат и список бэкапов умеют читать оба формата
        $compress = $false
        if ($script:Config -and $script:Config.backup -and $script:Config.backup.compressBackups) {
            $compress = $true
        }
        if ($compress -and (Get-Command Compress-Archive -ErrorAction SilentlyContinue)) {
            $zipPath = [System.IO.Path]::ChangeExtension($backupPath, 'zip')
            $zipTemp = [System.IO.Path]::ChangeExtension($backupPath, 'tmp.zip')
            try {
                Compress-Archive -LiteralPath $backupPath -DestinationPath $zipTemp -Force -ErrorAction Stop
                $null = Read-WuoBackup -Path $zipTemp
                # Публикуем архив только когда он полностью записан:
                # параллельный читатель не увидит недописанный ZIP
                Move-Item -LiteralPath $zipTemp -Destination $zipPath -Force -ErrorAction Stop
                Remove-Item -LiteralPath $backupPath -Force -ErrorAction Stop
                $backupPath = $zipPath
            }
            catch {
                Write-Host "[WARNING] Не удалось сжать бэкап - оставлен JSON: $($_.Exception.Message)" -ForegroundColor Yellow
                if (Test-Path $zipTemp) { Remove-Item $zipTemp -Force -ErrorAction SilentlyContinue }
            }
        }

        Write-Log -Level "SUCCESS" -Module "Restore" -Operation "CreateBackup" -Status "SUCCESS" -Message "Создан бэкап: $(Split-Path $backupPath -Leaf)"
        # Ограничение количества копий по категории (учитываем оба формата)
        try {
            $maxBackups = 10
            if ($script:Config -and $script:Config.backup -and $script:Config.backup.maxBackups) {
                $maxBackups = [int]$script:Config.backup.maxBackups
            }
            if ($maxBackups -gt 0) {
                $categoryBackups = Get-ChildItem -LiteralPath $script:BackupsPath -File -ErrorAction SilentlyContinue |
                                   Where-Object { $_.Name -like "${Category}_*" -and $_.Extension -in @('.json', '.zip') -and $_.Name -notlike '*.tmp.zip' } |
                                   Sort-Object LastWriteTime -Descending
                if ($categoryBackups.Count -gt $maxBackups) {
                    foreach ($old in @($categoryBackups | Select-Object -Skip $maxBackups)) {
                        try { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction Stop } catch {}
                    }
                }
            }
        }
        catch {
            Write-Host "[WARNING] Не удалось применить лимит количества копий: $($_.Exception.Message)" -ForegroundColor Yellow
        }

        # Общий лимит размера: при превышении оставляем только N последних сохранений
        $sizeLimitWarning = ''
        try {
            $maxSizeMB = 100.0
            $keepOnOverflow = 3
            if ($script:Config -and $script:Config.backup) {
                $parsedMax = [double]0
                if ([double]::TryParse([string]$script:Config.backup.maxSizeMB, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedMax) -and $parsedMax -gt 0) {
                    $maxSizeMB = $parsedMax
                }
                $parsedKeep = 0
                if ([int]::TryParse([string]$script:Config.backup.keepOnOverflow, [ref]$parsedKeep) -and $parsedKeep -ge 1) {
                    $keepOnOverflow = $parsedKeep
                }
            }

            $allBackups = @(Get-ChildItem -LiteralPath $script:BackupsPath -File -Recurse -ErrorAction SilentlyContinue |
                            Where-Object { $_.Extension -in @('.json', '.zip') -and $_.Name -notlike '*.tmp.zip' })
            # «Последние N» выбираем ТОЛЬКО среди реальных бэкапов корня backups\,
            # чтобы свежие settings_*.json из config_history не вытеснили их
            $rootBackups = @(Get-ChildItem -LiteralPath $script:BackupsPath -File -ErrorAction SilentlyContinue |
                             Where-Object { $_.Extension -in @('.json', '.zip') -and $_.Name -notlike '*.tmp.zip' })
            $totalBytes = [long](($allBackups | Measure-Object Length -Sum).Sum)
            if ($allBackups.Count -gt 0 -and $totalBytes -gt ($maxSizeMB * 1MB)) {
                $newest = @($rootBackups | Sort-Object LastWriteTime -Descending | Select-Object -First $keepOnOverflow)
                # Текущий бэкап НИКОГДА не удаляем, даже если он не попал в N последних
                $keepNames = @($newest | ForEach-Object { $_.FullName })
                if ($keepNames -notcontains $backupPath) { $keepNames += $backupPath }
                $toRemove = @($allBackups | Where-Object { $keepNames -notcontains $_.FullName })
                $removed = 0
                $failedRemove = 0
                foreach ($f in $toRemove) {
                    try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $removed++ }
                    catch { $failedRemove++ }
                }

                $remaining = @(Get-ChildItem -LiteralPath $script:BackupsPath -File -Recurse -ErrorAction SilentlyContinue |
                               Where-Object { $_.Extension -in @('.json', '.zip') -and $_.Name -notlike '*.tmp.zip' })
                $afterBytes = [long](($remaining | Measure-Object Length -Sum).Sum)
                $stillOver = $afterBytes -gt ($maxSizeMB * 1MB)
                $sizeLimitWarning = ("Лимит {0} МБ превышен ({1} МБ) - удалено {2}, ошибок {3}, осталось {4} МБ; оставлено последних: {5}" -f $maxSizeMB, [math]::Round($totalBytes/1MB,2), $removed, $failedRemove, [math]::Round($afterBytes/1MB,2), $keepOnOverflow)
                if ($stillOver) { $sizeLimitWarning += ' [ВНИМАНИЕ: лимит всё ещё превышен]' }
                Write-Host "[WARNING] $sizeLimitWarning" -ForegroundColor Yellow
                Write-Log -Level "WARNING" -Module "Restore" -Operation "BackupSizeLimit" -Status "PARTIAL" -Message $sizeLimitWarning
            }
        }
        catch {
            $sizeLimitWarning = "Ошибка очистки по лимиту размера: $($_.Exception.Message)"
            Write-Host "[WARNING] $sizeLimitWarning" -ForegroundColor Yellow
        }

        if (-not (Test-Path -LiteralPath $backupPath)) {
            Write-Host "[ОШИБКА] Новый бэкап был удалён при очистке - изменение НЕ применяется" -ForegroundColor Red
            Write-Log -Level "ERROR" -Module "Restore" -Operation "CreateBackup" -Status "FAILED" -Message "Backup removed by size limit"
            return $null
        }

        Write-Host "[OK] Резервная копия создана: $(Split-Path $backupPath -Leaf)" -ForegroundColor Green
        return $backupPath
    }
    catch {
        Write-Log -Level "ERROR" -Module "Restore" -Operation "CreateBackup" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Не удалось создать резервную копию: $_" -ForegroundColor Red
        return $null
    }
}

function Backup-RegistryKey {
    <#
    .SYNOPSIS
        Бэкап всех значений ветки реестра
    #>

    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)][string]$Description
    )

    try {
        # Ветка могла ещё не существовать. Это тоже надо запомнить:
        # при откате созданную нами ветку нужно удалить целиком
        $existed = Test-Path $Path
        $registryData = @{}

        if ($existed) {
            $item = Get-Item -LiteralPath $Path -ErrorAction Stop

            foreach ($valueName in $item.GetValueNames()) {
                # Пустое имя = значение по умолчанию
                $key = if ([string]::IsNullOrEmpty($valueName)) { "(default)" } else { $valueName }

                $rawValue = $item.GetValue($valueName, $null, 'DoNotExpandEnvironmentNames')
                $kind = $item.GetValueKind($valueName)

                # Binary сохраняем как массив чисел (JSON-friendly)
                if ($kind -eq 'Binary') {
                    $stored = if ($null -eq $rawValue) { @() } else { @($rawValue | ForEach-Object { [int]$_ }) }
                }
                elseif ($kind -eq 'MultiString') {
                    $stored = if ($null -eq $rawValue) { @() } else { @($rawValue) }
                }
                else {
                    $stored = $rawValue
                }

                $registryData[$key] = @{
                    Value = $stored
                    Type  = $kind.ToString()
                }
            }
        }
        else {
            Write-Host "[INFO] Ветка реестра отсутствует - откат удалит её после создания: $Path" -ForegroundColor Yellow
        }

        return New-Backup -Category "registry" -Description "$Description - $Path" -Data @{
            Path    = $Path
            Existed = $existed
            Values  = $registryData
        }
    }
    catch {
        Write-Log -Level "ERROR" -Module "Restore" -Operation "BackupRegistry" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Бэкап реестра не удался: $_" -ForegroundColor Red
        return $null
    }
}

function Backup-Services {
    <#
    .SYNOPSIS
        Бэкап состояния и типа запуска служб
    #>

    param(
        [Parameter(Mandatory=$true)][string[]]$ServiceNames,
        [Parameter(Mandatory=$true)][string]$Description
    )

    try {
        $servicesData = @()

        foreach ($serviceName in $ServiceNames) {
            $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
            if (-not $service) { continue }

            $startMode = "Unknown"
            try {
                $wmiService = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop
                if ($wmiService) { $startMode = $wmiService.StartMode }
            }
            catch {}

            # StartType не различает Automatic и Automatic (Delayed Start),
            # поэтому отдельно запоминаем флаг отложенного запуска
            $delayed = $false
            try {
                $svcReg = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName" -Name "DelayedAutostart" -ErrorAction Stop
                if ($null -ne $svcReg.DelayedAutostart) { $delayed = ([int]$svcReg.DelayedAutostart -eq 1) }
            }
            catch {}

            $servicesData += @{
                Name             = $service.Name
                DisplayName      = $service.DisplayName
                Status           = $service.Status.ToString()
                StartType        = $service.StartType.ToString()
                StartMode        = $startMode
                DelayedAutoStart = $delayed
            }
        }

        if ($servicesData.Count -eq 0) {
            Write-Host "[INFO] Не найдено служб для бэкапа" -ForegroundColor Yellow
            return $null
        }

        return New-Backup -Category "services" -Description $Description -Data $servicesData
    }
    catch {
        Write-Log -Level "ERROR" -Module "Restore" -Operation "BackupServices" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Бэкап служб не удался: $_" -ForegroundColor Red
        return $null
    }
}

function Backup-PowerPlan {
    <#
    .SYNOPSIS
        Бэкап активной схемы электропитания (GUID)
    #>

    param([Parameter(Mandatory=$true)][string]$Description)

    try {
        $currentPlanRaw = (powercfg /getactivescheme) -join " "
        $guid = $null

        if ($currentPlanRaw -match '([a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12})') {
            $guid = $matches[1]
        }

        if (-not $guid) { throw "Не удалось определить GUID активной схемы" }

        return New-Backup -Category "power" -Description $Description -Data @{
            ActiveGuid = $guid
            RawOutput  = $currentPlanRaw
        }
    }
    catch {
        Write-Log -Level "ERROR" -Module "Restore" -Operation "BackupPowerPlan" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Бэкап схемы питания не удался: $_" -ForegroundColor Red
        return $null
    }
}

function Get-BackupList {
    <#
    .SYNOPSIS
        Список резервных копий с фильтром по категории
    #>

    param([string]$Category)

    if (-not $script:BackupsPath) { Initialize-Restore }

    $backups = @()
    $files = Get-ChildItem -LiteralPath $script:BackupsPath -File -ErrorAction SilentlyContinue |
             Where-Object { $_.Extension -in @('.json', '.zip') -and $_.Name -notlike '*.tmp.zip' } |
             Sort-Object LastWriteTime -Descending

    foreach ($file in $files) {
        # Файл мог быть удалён параллельным тестом между перечислением и чтением
        if (-not (Test-Path -LiteralPath $file.FullName)) { continue }
        try {
            $data = Read-WuoBackup -Path $file.FullName
            if ($Category -and $data.Category -ne $Category) { continue }

            $backups += @{
                FileName    = $file.Name
                FilePath    = $file.FullName
                Timestamp   = $data.Timestamp
                Category    = $data.Category
                Description = $data.Description
                Size        = [math]::Round($file.Length / 1KB, 2)
            }
        }
        catch {
            if (-not (Test-Path -LiteralPath $file.FullName)) { continue }
            Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Битый бэкап пропущен: $($file.Name)" -ForegroundColor Yellow
        }
    }

    # Возвращаем массив как есть: вызывающие сами оборачивают в @()
    # (унарная запятая давала вложенный массив при @(...))
    return $backups
}

function Restore-FromBackup {
    <#
    .SYNOPSIS
        Восстановление из указанного файла бэкапа
    #>

    param([Parameter(Mandatory=$true)][string]$BackupPath)

    try {
        if (-not (Test-Path -LiteralPath $BackupPath)) {
            Write-Host "[ОШИБКА] Файл бэкапа не найден: $BackupPath" -ForegroundColor Red
            return $false
        }

        $backupData = Read-WuoBackup -Path $BackupPath

        Write-Host "`n[INFO] Восстановление из резервной копии:" -ForegroundColor Cyan
        Write-Host "  Дата:      $($backupData.Timestamp)" -ForegroundColor White
        Write-Host "  Категория: $($backupData.Category)" -ForegroundColor White
        Write-Host "  Описание:  $($backupData.Description)" -ForegroundColor White

        $confirm = Confirm-WuoDangerousAction -Prompt "`nПродолжить восстановление? (y/n)"
        if (-not $confirm) {
            Write-Host "[ОТМЕНА] Восстановление отменено" -ForegroundColor Yellow
            return $false
        }

        switch ($backupData.Category) {
            "registry" { Restore-RegistryFromBackup -Data $backupData.Data }
            "services" { Restore-ServicesFromBackup -Data $backupData.Data }
            "power"    { Restore-PowerFromBackup    -Data $backupData.Data }
            "network"  { Restore-NetworkFromBackup  -Data $backupData.Data }
            "startup"  { Restore-StartupFromBackup  -Data $backupData.Data }
            "system"   { Restore-SystemFromBackup   -Data $backupData.Data }
            default {
                Write-Host "[ОШИБКА] Неизвестная категория: $($backupData.Category)" -ForegroundColor Red
                return $false
            }
        }

        # Отдельные restore-функции глотают собственные ошибки и не возвращают
        # статус - не утверждаем безусловный успех
        Write-Log -Level "INFO" -Module "Restore" -Operation "Restore" -Status "DONE" -Message "Откат выполнен: $BackupPath (проверьте вывод выше на ошибки)"
        Write-Host "`n[INFO] Восстановление завершено. Если выше были ошибки - проверьте права и повторите." -ForegroundColor Yellow
        return $true
    }
    catch {
        Write-Log -Level "ERROR" -Module "Restore" -Operation "Restore" -Status "FAILED" -Message $_.Exception.Message
        Write-Host "[ОШИБКА] Ошибка восстановления: $_" -ForegroundColor Red
        return $false
    }
}

function Set-WuoRegistryValueRaw {
    <#
    .SYNOPSIS
        Запись/удаление значения реестра через .NET API. Нужно для значения по умолчанию:
        Set-ItemProperty в PowerShell 5.1 отклоняет пустое имя
    #>
    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)][AllowEmptyString()][string]$Name,
        [AllowNull()][object]$Value,
        [Microsoft.Win32.RegistryValueKind]$Kind = [Microsoft.Win32.RegistryValueKind]::String,
        [switch]$Remove
    )

    if ($Path -like 'HKLM:*') { $hive = [Microsoft.Win32.RegistryHive]::LocalMachine }
    elseif ($Path -like 'HKCU:*') { $hive = [Microsoft.Win32.RegistryHive]::CurrentUser }
    else { throw "Неподдерживаемый куст: $Path" }

    $sub = $Path.Substring($Path.IndexOf(':') + 1).TrimStart('\')
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, [Microsoft.Win32.RegistryView]::Default)
    try {
        $key = $base.OpenSubKey($sub, $true)
        if (-not $key) { throw "Ветка не найдена: $Path" }
        try {
            if ($Remove) { $key.DeleteValue($Name, $false) }
            else { $key.SetValue($Name, $Value, $Kind) }
        }
        finally { $key.Dispose() }
    }
    finally { $base.Dispose() }
}

function Restore-RegistryFromBackup {
    <#
    .SYNOPSIS
        Восстановление значений реестра с корректными типами
    #>

    param([object]$Data)

    $path = $Data.Path
    $values = $Data.Values

    # Ветки не было до изменения - значит её создала программа, откат = удалить ветку
    $existedBefore = $true
    if ($Data.PSObject.Properties.Name -contains 'Existed' -and $Data.Existed -eq $false) {
        $existedBefore = $false
    }

    if (-not $existedBefore) {
        if (Test-Path $path) {
            Remove-Item -Path $path -Recurse -Force -ErrorAction Stop
            Write-Host "[OK] Удалена созданная программой ветка: $path" -ForegroundColor Green
        }
        else {
            Write-Host "[OK] Созданная программа ветка уже отсутствует: $path" -ForegroundColor Green
        }
        return
    }

    if (-not (Test-Path $path)) {
        New-Item -Path $path -Force -ErrorAction Stop | Out-Null
    }

    $restored = 0
    $failed = 0
    $backupNames = @()

    if ($values) {
        foreach ($prop in $values.PSObject.Properties) {
            $valueName = if ($prop.Name -eq "(default)") { "" } else { $prop.Name }
            $backupNames += $valueName
            $valueData = $prop.Value

            try {
                # ВАЖНО: правильный enum - Microsoft.Win32.RegistryValueKind
                $kind = [Microsoft.Win32.RegistryValueKind]$valueData.Type
                $value = $valueData.Value

                # Приводим типы обратно из JSON
                switch ($kind.ToString()) {
                    "Binary"      { $value = [byte[]]@($value) }
                    "MultiString" { $value = [string[]]@($value) }
                    "DWord"       { $value = [int]$value }
                    "QWord"       { $value = [long]$value }
                    default       { $value = [string]$value }
                }

                if ($valueName -eq '') {
                    Set-WuoRegistryValueRaw -Path $path -Name '' -Value $value -Kind $kind
                }
                else {
                    Set-ItemProperty -LiteralPath $path -Name $valueName -Value $value -Type $kind -ErrorAction Stop
                }
                $restored++
            }
            catch {
                $failed++
                Write-Host "[ОШИБКА] Значение '$valueName' не восстановлено: $($_.Exception.Message)" -ForegroundColor Red
            }
        }
    }

    # Значения, которых не было в бэкапе, создала программа - убираем их,
    # иначе откат оставляет новые ключи (например, GameDVR_Enabled)
    $explicitRemove = @()
    if ($Data.PSObject.Properties.Name -contains 'RemoveValues' -and $Data.RemoveValues) {
        $explicitRemove = @($Data.RemoveValues)
    }

    $item = Get-Item -LiteralPath $path -ErrorAction Stop
    foreach ($currentName in @($item.GetValueNames())) {
        if (($backupNames -notcontains $currentName) -or ($explicitRemove -contains $currentName)) {
            try {
                if ($currentName -eq '') { Set-WuoRegistryValueRaw -Path $path -Name '' -Remove }
                else { Remove-ItemProperty -LiteralPath $path -Name $currentName -Force -ErrorAction Stop }
                Write-Host "[OK] Удалено созданное значение: $currentName" -ForegroundColor Green
            }
            catch {
                Write-Host "[ОШИБКА] Не удалось удалить значение '$currentName': $($_.Exception.Message)" -ForegroundColor Red
            }
        }
    }

    Write-Host "[OK] Реестр восстановлен: $path (успешно: $restored, ошибок: $failed)" -ForegroundColor Green
}

function Restore-ServicesFromBackup {
    param([object]$Data)

    foreach ($serviceData in $Data) {
        $serviceName = $serviceData.Name
        $startType = $serviceData.StartType
        $delayed = $false
        if ($serviceData.PSObject.Properties.Name -contains 'DelayedAutoStart' -and $serviceData.DelayedAutoStart) {
            $delayed = $true
        }

        try {
            # Automatic/Manual/Disabled - валидные значения для Set-Service
            if ($startType -in @("Automatic", "Manual", "Disabled")) {
                Set-Service -Name $serviceName -StartupType $startType -ErrorAction Stop

                # Возвращаем отложенный запуск, если он был
                if ($startType -eq 'Automatic' -and $delayed) {
                    $null = & sc.exe config $serviceName start= delayed-auto 2>&1
                    if ($LASTEXITCODE -ne 0) {
                        try {
                            Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName" -Name "DelayedAutostart" -Value 1 -Type DWord -ErrorAction Stop
                        }
                        catch {
                            Write-Host "[WARNING] $serviceName : не удалось вернуть отложенный запуск" -ForegroundColor Yellow
                        }
                    }
                    Write-Host "[OK] Служба восстановлена: $serviceName -> Automatic (Delayed Start)" -ForegroundColor Green
                }
                else {
                    Write-Host "[OK] Служба восстановлена: $serviceName -> $startType" -ForegroundColor Green
                }
            }
            else {
                Write-Host "[SKIP] $serviceName : тип '$startType' не поддерживается Set-Service" -ForegroundColor Yellow
                continue
            }

            # Возвращаем прежнее состояние работы
            if ($serviceData.Status -eq "Running") {
                Start-Service -Name $serviceName -ErrorAction SilentlyContinue
            }
            elseif ($serviceData.Status -eq "Stopped") {
                Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
            }
        }
        catch {
            Write-Host "[ОШИБКА] Служба $serviceName не восстановлена: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function Restore-PowerFromBackup {
    param([object]$Data)

    $guid = $Data.ActiveGuid
    if (-not $guid) {
        Write-Host "[ОШИБКА] В бэкапе нет GUID схемы питания" -ForegroundColor Red
        return
    }

    powercfg /setactive $guid
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[OK] Схема питания восстановлена: $guid" -ForegroundColor Green
    }
    else {
        Write-Host "[ОШИБКА] powercfg не смог активировать схему $guid" -ForegroundColor Red
    }

    # В бэкапе состояния процессора дополнительно сохранены AC/DC-индексы
    if ($Data.PSObject.Properties.Name -contains 'Processor' -and $Data.Processor) {
        $p = $Data.Processor
        $ok = $true
        foreach ($pair in @(
            @{ Cmd = '/setacvalueindex'; Setting = 'PROCTHROTTLEMIN'; Value = $p.AcMin },
            @{ Cmd = '/setacvalueindex'; Setting = 'PROCTHROTTLEMAX'; Value = $p.AcMax },
            @{ Cmd = '/setdcvalueindex'; Setting = 'PROCTHROTTLEMIN'; Value = $p.DcMin },
            @{ Cmd = '/setdcvalueindex'; Setting = 'PROCTHROTTLEMAX'; Value = $p.DcMax }
        )) {
            if ($null -eq $pair.Value) { continue }
            $null = & powercfg $pair.Cmd SCHEME_CURRENT SUB_PROCESSOR $pair.Setting ([int]$pair.Value) 2>&1
            if ($LASTEXITCODE -ne 0) { $ok = $false }
        }
        $null = & powercfg /setactive SCHEME_CURRENT 2>&1
        if ($ok) { Write-Host "[OK] Индексы процессора восстановлены" -ForegroundColor Green }
        else { Write-Host "[ОШИБКА] Часть индексов процессора не восстановлена" -ForegroundColor Red }
    }
}

function Restore-NetworkFromBackup {
    param([object]$Data)

    foreach ($entry in $Data) {
        try {
            $index = [int]$entry.InterfaceIndex
            $servers = $entry.DNSServers

            # Если до изменения DNS приходил от DHCP, адреса из Get-DnsClientServerAddress
            # нельзя выставлять статически - нужно именно вернуть автоматический режим
            $wasDhcp = $false
            if ($entry.PSObject.Properties.Name -contains 'WasDhcp' -and $entry.WasDhcp) { $wasDhcp = $true }

            if ($wasDhcp -or [string]::IsNullOrWhiteSpace($servers)) {
                Set-DnsClientServerAddress -InterfaceIndex $index -ResetServerAddresses -ErrorAction Stop
                Write-Host "[OK] DNS сброшен на авто: $($entry.InterfaceAlias)" -ForegroundColor Green
            }
            else {
                $addresses = $servers -split "," | Where-Object { $_.Trim() }
                Set-DnsClientServerAddress -InterfaceIndex $index -ServerAddresses $addresses -ErrorAction Stop
                Write-Host "[OK] DNS восстановлен: $($entry.InterfaceAlias) -> $servers" -ForegroundColor Green
            }
        }
        catch {
            Write-Host "[ОШИБКА] DNS не восстановлен для $($entry.InterfaceAlias): $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function Restore-StartupFromBackup {
    <#
    .SYNOPSIS
        Откат автозагрузки. Принимает как одну запись, так и массив записей
        (например, список задач телеметрии из Performance.ps1)
    #>

    param([object]$Data)

    foreach ($item in @($Data)) {
        if (-not $item) { continue }

        try {
            switch ($item.Type) {
                "Registry" {
                    if (-not (Test-Path $item.Path)) {
                        New-Item -Path $item.Path -Force | Out-Null
                    }
                    $kind = [Microsoft.Win32.RegistryValueKind]::String
                    if ($item.PSObject.Properties.Name -contains 'ValueKind' -and $item.ValueKind) {
                        try { $kind = [Microsoft.Win32.RegistryValueKind]$item.ValueKind } catch {}
                    }
                    Set-ItemProperty -LiteralPath $item.Path -Name $item.Name -Value $item.Command -Type $kind -ErrorAction Stop
                    Write-Host "[OK] Автозагрузка восстановлена: $($item.Name)" -ForegroundColor Green
                }
                "Folder" {
                    $backupFolder = Join-Path $script:BackupsPath "startup_disabled"
                    $fileName = [System.IO.Path]::GetFileName($item.Path)
                    if ($item.PSObject.Properties.Name -contains 'BackupFileName' -and $item.BackupFileName) {
                        $fileName = [string]$item.BackupFileName
                    }
                    $sourcePath = Join-Path $backupFolder $fileName

                    if (Test-Path $sourcePath) {
                        $targetDir = Split-Path $item.Path -Parent
                        if (-not (Test-Path $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
                        Move-Item -Path $sourcePath -Destination $item.Path -Force -ErrorAction Stop
                        Write-Host "[OK] Файл автозагрузки возвращён: $($item.Name)" -ForegroundColor Green
                    }
                    else {
                        Write-Host "[ОШИБКА] Файл не найден в бэкапе: $sourcePath" -ForegroundColor Red
                    }
                }
                "ScheduledTask" {
                    Enable-ScheduledTask -TaskName $item.Name -TaskPath $item.Path -ErrorAction Stop | Out-Null
                    Write-Host "[OK] Задача включена: $($item.Name)" -ForegroundColor Green
                }
                default {
                    Write-Host "[ОШИБКА] Неизвестный тип автозагрузки: $($item.Type)" -ForegroundColor Red
                }
            }
        }
        catch {
            Write-Host "[ОШИБКА] Откат автозагрузки не удался ($($item.Name)): $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function Restore-SystemFromBackup {
    <#
    .SYNOPSIS
        Откат системных бэкапов, у которых есть собственный Kind.
        Раньше категория system не откатывалась вообще
    #>

    param([object]$Data)

    if (-not $Data) {
        Write-Host "[INFO] Системный бэкап пуст" -ForegroundColor Yellow
        return
    }

    $kind = ""
    if ($Data.PSObject.Properties.Name -contains 'Kind') { $kind = [string]$Data.Kind }

    switch ($kind) {
        "pagefile" {
            if (Get-Command Restore-WuoPageFileFromBackup -ErrorAction SilentlyContinue) {
                Restore-WuoPageFileFromBackup -Data $Data
            }
            else {
                Write-Host "[ОШИБКА] Модуль PowerPlan недоступен - откат подкачки невозможен" -ForegroundColor Red
            }
        }
        "trim" {
            # Программа принципиально не отключает TRIM, поэтому назад его не выключаем
            $oldValues = @()
            if ($Data.PSObject.Properties.Name -contains 'Values' -and $Data.Values) {
                $oldValues = @($Data.Values.PSObject.Properties | ForEach-Object { [int]$_.Value })
            }
            if (@($oldValues | Where-Object { $_ -ne 0 }).Count -gt 0) {
                Write-Host "[INFO] До включения TRIM был отключён, но программа не отключает TRIM обратно" -ForegroundColor Yellow
                Write-Host "[INFO] Это защита SSD: возврат к DisableDeleteNotify=1 намеренно не выполняется" -ForegroundColor Yellow
            }
            else {
                Write-Host "[OK] TRIM уже был включён - откат не требуется" -ForegroundColor Green
            }
        }
        "tasks" {
            $items = @()
            foreach ($t in @($Data.Tasks)) {
                $items += @{ Type = "ScheduledTask"; Name = $t.TaskName; Path = $t.TaskPath }
            }
            Restore-StartupFromBackup -Data $items
        }
        default {
            if ($Data.PSObject.Properties.Name -contains 'Tasks') {
                $items = @()
                foreach ($t in @($Data.Tasks)) {
                    $items += @{ Type = "ScheduledTask"; Name = $t.TaskName; Path = $t.TaskPath }
                }
                Restore-StartupFromBackup -Data $items
            }
            else {
                Write-Host "[INFO] Системный бэкап не содержит откатываемых параметров" -ForegroundColor Yellow
            }
        }
    }
}

function Invoke-Restore {
    <#
    .SYNOPSIS
        Интерактивное меню восстановления (пункт 16 главного меню)
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║         ВОССТАНОВЛЕНИЕ НАСТРОЕК                                ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        Write-Host "`n  1. Показать все резервные копии" -ForegroundColor White
        Write-Host "  2. Восстановить из конкретной копии" -ForegroundColor White
        Write-Host "  3. Восстановить последнюю копию" -ForegroundColor White
        Write-Host "  4. Откатить все копии категории" -ForegroundColor White
        Write-Host "  5. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Show-AllBackups }
            "2" { Restore-FromSpecificBackup }
            "3" { Restore-LatestBackup }
            "4" { Restore-CategoryBackups }
            "5" { return }
            default {
                Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red
                Start-Sleep -Seconds 1
            }
        }
    }
}

function Show-AllBackups {
    Write-Host "`n[INFO] Список резервных копий:" -ForegroundColor Cyan

    $backups = @(Get-BackupList)
    if ($backups.Count -eq 0) {
        Write-Host "[INFO] Резервные копии не найдены" -ForegroundColor Yellow
        return
    }

    Write-Host ""
    Write-Host ("{0,-4} {1,-20} {2,-10} {3,-9} {4}" -f "№", "Дата", "Категория", "Размер", "Описание") -ForegroundColor Yellow
    Write-Host ("-" * 88) -ForegroundColor Gray

    for ($i = 0; $i -lt $backups.Count; $i++) {
        $b = $backups[$i]
        $desc = if ($b.Description.Length -gt 34) { $b.Description.Substring(0, 32) + ".." } else { $b.Description }
        Write-Host ("{0,-4} {1,-20} {2,-10} {3,-9} {4}" -f ($i + 1), $b.Timestamp, $b.Category, "$($b.Size)КБ", $desc) -ForegroundColor White
    }

    Write-Host "`nВсего копий: $($backups.Count)" -ForegroundColor Cyan
    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Restore-FromSpecificBackup {
    $backups = @(Get-BackupList)
    if ($backups.Count -eq 0) {
        Write-Host "[INFO] Резервные копии не найдены" -ForegroundColor Yellow
        return
    }

    Write-Host "`n[INFO] Выберите копию для восстановления:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $backups.Count; $i++) {
        Write-Host "  $($i + 1). [$($backups[$i].Category)] $($backups[$i].Description) ($($backups[$i].Timestamp))" -ForegroundColor White
    }

    $choice = Read-Host "`nНомер (0 - отмена)"
    $index = 0
    if (-not [int]::TryParse($choice, [ref]$index)) {
        Write-Host "[ОШИБКА] Нужно ввести число" -ForegroundColor Red
        return
    }
    if ($index -eq 0) { return }
    if ($index -lt 1 -or $index -gt $backups.Count) {
        Write-Host "[ОШИБКА] Неверный номер" -ForegroundColor Red
        return
    }

    Restore-FromBackup -BackupPath $backups[$index - 1].FilePath
}

function Restore-LatestBackup {
    $backups = @(Get-BackupList)
    if ($backups.Count -eq 0) {
        Write-Host "[INFO] Резервные копии не найдены" -ForegroundColor Yellow
        return
    }

    $latest = $backups[0]
    Write-Host "`n[INFO] Последняя копия:" -ForegroundColor Cyan
    Write-Host "  Дата:      $($latest.Timestamp)" -ForegroundColor White
    Write-Host "  Категория: $($latest.Category)" -ForegroundColor White
    Write-Host "  Описание:  $($latest.Description)" -ForegroundColor White

    Restore-FromBackup -BackupPath $latest.FilePath
}

function Restore-CategoryBackups {
    Write-Host "`nКатегории:" -ForegroundColor Yellow
    Write-Host "  1. registry  2. services  3. power  4. network  5. startup  6. system (подкачка/TRIM/задачи)" -ForegroundColor White

    $choice = Read-Host "`nВыбор (0 - отмена)"
    $map = @{ "1"="registry"; "2"="services"; "3"="power"; "4"="network"; "5"="startup"; "6"="system" }
    if (-not $map.ContainsKey($choice)) { return }

    $category = $map[$choice]
    $backups = @(Get-BackupList -Category $category)

    if ($backups.Count -eq 0) {
        Write-Host "[INFO] Копий категории '$category' нет" -ForegroundColor Yellow
        return
    }

    Write-Host "`n[WARNING] Будет применён откат по $($backups.Count) копиям категории '$category'" -ForegroundColor Yellow
    Write-Host "Копии применяются от новых к старым." -ForegroundColor Gray
    $confirm = Confirm-WuoDangerousAction -Prompt "Продолжить? (y/n)"
    if (-not $confirm) { return }

    $failedCount = 0
    foreach ($b in $backups) {
        Write-Host "`n--- $($b.Timestamp) : $($b.Description) ---" -ForegroundColor Cyan
        try {
            $data = Read-WuoBackup -Path $b.FilePath
            switch ($data.Category) {
                "registry" { Restore-RegistryFromBackup -Data $data.Data }
                "services" { Restore-ServicesFromBackup -Data $data.Data }
                "power"    { Restore-PowerFromBackup    -Data $data.Data }
                "network"  { Restore-NetworkFromBackup  -Data $data.Data }
                "startup"  { Restore-StartupFromBackup  -Data $data.Data }
                "system"   { Restore-SystemFromBackup   -Data $data.Data }
                default    { Write-Host "[ОШИБКА] Неизвестная категория бэкапа: $($data.Category)" -ForegroundColor Red }
            }
        }
        catch {
            $failedCount++
            Write-Host "[ОШИБКА] Копия $($b.FileName) не применена: $_" -ForegroundColor Red
        }
    }

    $status = if ($failedCount -gt 0) { "PARTIAL" } else { "SUCCESS" }
    Write-Log -Level $(if ($failedCount -gt 0) { "WARNING" } else { "SUCCESS" }) -Module "Restore" -Operation "RestoreCategory" -Status $status -Message "Категория: $category, копий: $($backups.Count), ошибок: $failedCount"
    Write-Host "`n[$status] Откат категории завершён" -ForegroundColor $(if ($failedCount -gt 0) { "Yellow" } else { "Green" })
    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

Initialize-Restore
