<#
.SYNOPSIS
    Модуль накопителей
.DESCRIPTION
    Тип носителя, свободное место, TRIM, штатная оптимизация, данные счётчиков надёжности.
    SSD не дефрагментируется, TRIM не отключается, обслуживание не выключается
#>

function Get-WuoVolumeMap {
    <#
    .SYNOPSIS
        Сопоставление том -> раздел -> физический диск -> тип носителя
    #>

    $result = @()

    if (-not (Get-Command Get-Volume -ErrorAction SilentlyContinue)) {
        Write-Host "[ОШИБКА] Командлеты модуля Storage недоступны в этой системе" -ForegroundColor Red
        return $result
    }

    try {
        # DriveLetter у тома без буквы - это [char]0, а не $null, и в PowerShell он истинен.
        # Поэтому проверяем именно букву, иначе в список попадают служебные разделы.
        $volumes = @(Get-Volume -ErrorAction Stop | Where-Object { $_.DriveType -eq 'Fixed' -and $_.DriveLetter -match '^[A-Za-z]$' })
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось получить список томов: $_" -ForegroundColor Red
        return $result
    }

    $physical = @()
    try { $physical = @(Get-PhysicalDisk -ErrorAction Stop) } catch {}

    foreach ($v in $volumes) {
        $media = "Unspecified"
        $bus = "Unknown"
        $diskNumber = $null
        $friendly = "Неизвестно"

        try {
            $partition = Get-Partition -DriveLetter $v.DriveLetter -ErrorAction Stop
            $diskNumber = [int]$partition.DiskNumber
            $pd = $physical | Where-Object { [string]$_.DeviceId -eq [string]$diskNumber } | Select-Object -First 1
            if ($pd) {
                $media = $pd.MediaType.ToString()
                $bus = $pd.BusType.ToString()
                $friendly = $pd.FriendlyName
            }
        }
        catch {}

        $sizeGB = [math]::Round($v.Size / 1GB, 2)
        $freeGB = [math]::Round($v.SizeRemaining / 1GB, 2)
        $usedPercent = if ($v.Size -gt 0) { [math]::Round((($v.Size - $v.SizeRemaining) / $v.Size) * 100, 1) } else { 0 }

        $result += [pscustomobject]@{
            DriveLetter  = $v.DriveLetter
            FileSystem   = $v.FileSystem
            SizeGB       = $sizeGB
            FreeGB       = $freeGB
            UsedPercent  = $usedPercent
            MediaType    = $media
            BusType      = $bus
            DiskNumber   = $diskNumber
            FriendlyName = $friendly
        }
    }

    return $result
}

function Show-WuoStorageHealth {
    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         СОСТОЯНИЕ НАКОПИТЕЛЕЙ                                  ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    try {
        $disks = @(Get-PhysicalDisk -ErrorAction Stop)
    }
    catch {
        $disks = @()
        Write-Host "`n[INFO] Get-PhysicalDisk недоступен, используется WMI" -ForegroundColor Yellow
        try {
            Get-CimInstance -ClassName Win32_DiskDrive -ErrorAction Stop | ForEach-Object {
                Write-Host "  $($_.Model)" -ForegroundColor White
                Write-Host "    Размер: $([math]::Round($_.Size / 1GB, 2)) ГБ | Интерфейс: $($_.InterfaceType) | Статус: $($_.Status)" -ForegroundColor Gray
            }
        }
        catch { Write-Host "  Данные недоступны" -ForegroundColor Gray }
    }

    if ($disks.Count -gt 0) {
        Write-Host "`n[Физические диски]" -ForegroundColor Yellow
        foreach ($d in $disks) {
            $healthColor = switch ([string]$d.HealthStatus) {
                "Healthy"   { "Green" }
                "Warning"   { "Yellow" }
                "Unhealthy" { "Red" }
                default     { "Gray" }
            }
            Write-Host "  $($d.FriendlyName)" -ForegroundColor White
            Write-Host "    Тип: $($d.MediaType) | Шина: $($d.BusType) | Размер: $([math]::Round($d.Size / 1GB, 2)) ГБ" -ForegroundColor Gray
            Write-Host "    Здоровье: $($d.HealthStatus) | Режим работы: $($d.OperationalStatus)" -ForegroundColor $healthColor

            if ($d.HealthStatus -ne 'Healthy') {
                Write-Host "    [WARNING] Сделайте резервную копию данных этого диска" -ForegroundColor Red
            }
        }
    }

    $volumes = @(Get-WuoVolumeMap)
    if ($volumes.Count -gt 0) {
        Write-Host "`n[Тома]" -ForegroundColor Yellow
        foreach ($v in $volumes) {
            $color = if ($v.UsedPercent -gt 90) { "Red" } elseif ($v.UsedPercent -gt 75) { "Yellow" } else { "Green" }
            Write-Host "  $($v.DriveLetter): [$($v.MediaType)/$($v.BusType)] $($v.FreeGB) ГБ свободно из $($v.SizeGB) ГБ ($($v.UsedPercent)%)" -ForegroundColor $color
            if ($v.MediaType -eq "Unspecified") {
                Write-Host "      Тип носителя не определён - оптимизацию выберет Windows" -ForegroundColor Gray
            }
        }
    }

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Test-WuoTrim {
    <#
    .SYNOPSIS
        Проверка TRIM. Разбор по значению, а не по локализованному тексту
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         ПРОВЕРКА TRIM (Delete Notify)                          ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    # fsutil behavior query читается и без повышения - проверяем всегда,
    # а понятное сообщение показываем только при реальном отказе доступа
    $out = (fsutil behavior query DisableDeleteNotify) 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "`n[ОШИБКА] fsutil вернул код $LASTEXITCODE" -ForegroundColor Red
        Write-Host ($out -join "`n") -ForegroundColor Gray
        return $null
    }

    $text = $out -join "`n"
    Write-Host "`nВывод fsutil:" -ForegroundColor Gray
    Write-Host $text -ForegroundColor Gray

    $results = @{}
    foreach ($line in $out) {
        $s = [string]$line
        if ($s -match 'DisableDeleteNotify\s*=\s*(\d+)') {
            $value = [int]$matches[1]
            $fs = "Общее"
            if ($s -match 'NTFS') { $fs = "NTFS" }
            elseif ($s -match 'ReFS') { $fs = "ReFS" }
            $results[$fs] = $value
        }
    }

    if ($results.Count -eq 0) {
        Write-Host "`n[INFO] Не удалось разобрать вывод - формат отличается от ожидаемого" -ForegroundColor Yellow
        return $null
    }

    Write-Host ""
    foreach ($fs in $results.Keys) {
        $v = $results[$fs]
        if ($v -eq 0) {
            Write-Host "  $fs : TRIM включён (DisableDeleteNotify=0) - это правильно" -ForegroundColor Green
        }
        else {
            Write-Host "  $fs : TRIM ОТКЛЮЧЁН (DisableDeleteNotify=$v) - SSD будет деградировать" -ForegroundColor Red
        }
    }

    Write-Host "`n[INFO] Программа никогда не отключает TRIM" -ForegroundColor Yellow
    return $results
}

function Set-WuoTrimEnable {
    <#
    .SYNOPSIS
        Включение TRIM, если он был отключён. Только включение
    #>

    Write-Host "`n[INFO] Включение TRIM..." -ForegroundColor Cyan

    if (-not (Test-AdminRequired)) { return }

    $current = Test-WuoTrim
    if (-not $current) {
        Write-Host "[ОШИБКА] Исходное состояние не определено - изменение не выполняется" -ForegroundColor Red
        return
    }

    $needFix = $false
    foreach ($fs in $current.Keys) { if ($current[$fs] -ne 0) { $needFix = $true } }

    if (-not $needFix) {
        Write-Host "`n[SKIP] TRIM уже включён" -ForegroundColor Gray
        return
    }

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "Включить TRIM (DisableDeleteNotify=0)? (y/n)"
    if (-not $confirm) { return }

    $backup = New-Backup -Category "system" -Description "Состояние TRIM перед включением" -Data @{ Kind = "trim"; Values = $current }
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    try {
        $out = (fsutil behavior set DisableDeleteNotify 0) 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host "[OK] TRIM включён" -ForegroundColor Green
            Write-Log -Level "SUCCESS" -Module "Storage" -Operation "EnableTrim" -Status "SUCCESS" -OriginalValue ($current.Values -join ',') -NewValue "0"
        }
        else {
            Write-Host "[ОШИБКА] fsutil вернул код $LASTEXITCODE : $($out -join ' ')" -ForegroundColor Red
        }
    }
    catch {
        Write-Host "[ОШИБКА] $_" -ForegroundColor Red
    }
}

function Optimize-WuoVolume {
    <#
    .SYNOPSIS
        Штатная оптимизация. Для SSD - ReTrim, для HDD - дефрагментация,
        при неизвестном типе носителя решение отдаётся Windows
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         ОПТИМИЗАЦИЯ НАКОПИТЕЛЕЙ                                ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    if (-not (Test-AdminRequired)) { return }

    if (-not (Get-Command Optimize-Volume -ErrorAction SilentlyContinue)) {
        Write-Host "`n[ОШИБКА] Optimize-Volume недоступен. Используйте 'Оптимизация дисков' (dfrgui.exe)" -ForegroundColor Red
        return
    }

    $volumes = @(Get-WuoVolumeMap)
    if ($volumes.Count -eq 0) {
        Write-Host "[INFO] Подходящие тома не найдены" -ForegroundColor Yellow
        return
    }

    Write-Host "`nДоступные тома:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $volumes.Count; $i++) {
        $v = $volumes[$i]
        Write-Host "  $($i + 1). $($v.DriveLetter): [$($v.MediaType)/$($v.BusType)] $($v.FreeGB) ГБ свободно" -ForegroundColor White
    }
    Write-Host "  A. Все тома" -ForegroundColor Yellow
    Write-Host "  0. Отмена" -ForegroundColor Gray

    $choice = Read-Host "`nВыбор"
    if ($choice -eq '0' -or [string]::IsNullOrWhiteSpace($choice)) { return }

    $selected = @()
    if ($choice -eq 'A' -or $choice -eq 'a') { $selected = $volumes }
    else {
        $index = 0
        if (-not [int]::TryParse($choice, [ref]$index)) { Write-Host "[ОШИБКА] Нужно число" -ForegroundColor Red; return }
        if ($index -lt 1 -or $index -gt $volumes.Count) { Write-Host "[ОШИБКА] Неверный номер" -ForegroundColor Red; return }
        $selected = @($volumes[$index - 1])
    }

    Write-Host "`nПлан операций:" -ForegroundColor Yellow
    foreach ($v in $selected) {
        $op = switch ($v.MediaType) {
            "SSD"   { "ReTrim (без дефрагментации)" }
            "HDD"   { "дефрагментация" }
            default { "режим по умолчанию (выбирает Windows)" }
        }
        Write-Host "  $($v.DriveLetter): -> $op" -ForegroundColor White
    }
    Write-Host "`n[INFO] Операция может занять длительное время. Прерывание не выполняется автоматически" -ForegroundColor Yellow

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "Запустить? (y/n)"
    if (-not $confirm) { return }

    foreach ($v in $selected) {
        Write-Host "`n--- Том $($v.DriveLetter): ---" -ForegroundColor Cyan
        $sw = [System.Diagnostics.Stopwatch]::StartNew()

        try {
            switch ($v.MediaType) {
                "SSD" {
                    Write-Host "  Выполняется ReTrim..." -ForegroundColor Gray
                    Optimize-Volume -DriveLetter $v.DriveLetter -ReTrim -ErrorAction Stop
                }
                "HDD" {
                    Write-Host "  Выполняется дефрагментация (может занять минуты)..." -ForegroundColor Gray
                    Optimize-Volume -DriveLetter $v.DriveLetter -Defrag -ErrorAction Stop
                }
                default {
                    Write-Host "  Тип носителя не определён - Windows выберет корректную операцию..." -ForegroundColor Gray
                    Optimize-Volume -DriveLetter $v.DriveLetter -ErrorAction Stop
                }
            }
            $sw.Stop()
            Write-Host "  [OK] Готово за $([math]::Round($sw.Elapsed.TotalSeconds, 1)) сек" -ForegroundColor Green
            Write-Log -Level "SUCCESS" -Module "Storage" -Operation "OptimizeVolume" -Status "SUCCESS" -Message "$($v.DriveLetter): $($v.MediaType)"
        }
        catch {
            $sw.Stop()
            Write-Host "  [ОШИБКА] $($_.Exception.Message)" -ForegroundColor Red
            Write-Log -Level "ERROR" -Module "Storage" -Operation "OptimizeVolume" -Status "FAILED" -Message "$($v.DriveLetter): $($_.Exception.Message)"
        }
    }

    Write-Host "`n[INFO] Плановое обслуживание дисков Windows не отключалось" -ForegroundColor Yellow
    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Show-WuoStorageReliability {
    <#
    .SYNOPSIS
        Счётчики надёжности. Temperature есть у Get-StorageReliabilityCounter, а не у Get-PhysicalDisk
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         СЧЁТЧИКИ НАДЁЖНОСТИ НАКОПИТЕЛЕЙ                        ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    if (-not (Get-Command Get-StorageReliabilityCounter -ErrorAction SilentlyContinue)) {
        Write-Host "`n[INFO] Командлет Get-StorageReliabilityCounter недоступен" -ForegroundColor Yellow
        Write-Host "[INFO] Альтернатива: сторонние SMART-утилиты или утилита производителя SSD" -ForegroundColor Yellow
        return
    }

    try {
        $disks = @(Get-PhysicalDisk -ErrorAction Stop)
    }
    catch {
        Write-Host "`n[ОШИБКА] Не удалось получить диски: $_" -ForegroundColor Red
        return
    }

    $any = $false
    foreach ($d in $disks) {
        Write-Host "`n  $($d.FriendlyName)" -ForegroundColor Yellow
        try {
            $c = $d | Get-StorageReliabilityCounter -ErrorAction Stop
            $any = $true

            if ($null -ne $c.Temperature) { Write-Host "    Температура:      $($c.Temperature) °C" -ForegroundColor White }
            else { Write-Host "    Температура:      не сообщается устройством" -ForegroundColor Gray }

            if ($null -ne $c.PowerOnHours) { Write-Host "    Наработка:        $($c.PowerOnHours) ч" -ForegroundColor White }
            if ($null -ne $c.Wear) { Write-Host "    Износ (Wear):     $($c.Wear)" -ForegroundColor White }
            if ($null -ne $c.ReadErrorsTotal) { Write-Host "    Ошибок чтения:    $($c.ReadErrorsTotal)" -ForegroundColor White }
            if ($null -ne $c.WriteErrorsTotal) { Write-Host "    Ошибок записи:    $($c.WriteErrorsTotal)" -ForegroundColor White }
        }
        catch {
            Write-Host "    Счётчики недоступны (нужны права администратора или поддержка драйвером)" -ForegroundColor Gray
        }
    }

    if (-not $any) {
        Write-Host "`n[INFO] Ни один диск не отдал счётчики. Программа не подставляет выдуманные значения" -ForegroundColor Yellow
    }

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Invoke-StorageOptimization {
    <#
    .SYNOPSIS
        Пункт 7 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║              НАКОПИТЕЛИ (SSD / HDD / NVMe)                     ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        Write-Host "`n  1. Состояние накопителей и свободное место" -ForegroundColor White
        Write-Host "  2. Проверить TRIM" -ForegroundColor White
        Write-Host "  3. Включить TRIM (если отключён)" -ForegroundColor White
        Write-Host "  4. Оптимизация дисков штатными средствами" -ForegroundColor White
        Write-Host "  5. Счётчики надёжности (температура, наработка, износ)" -ForegroundColor White
        Write-Host "  6. Открыть 'Оптимизация дисков' Windows" -ForegroundColor White
        Write-Host "  7. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Show-WuoStorageHealth }
            "2" { Test-WuoTrim | Out-Null; Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray; try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {} }
            "3" { Set-WuoTrimEnable }
            "4" { Optimize-WuoVolume }
            "5" { Show-WuoStorageReliability }
            "6" {
                try { Start-Process "dfrgui.exe" -ErrorAction Stop; Write-Host "[OK] Открыто окно оптимизации дисков" -ForegroundColor Green }
                catch { Write-Host "[ОШИБКА] $_" -ForegroundColor Red }
            }
            "7" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}
