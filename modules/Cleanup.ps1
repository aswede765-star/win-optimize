<#
.SYNOPSIS
    Модуль очистки системы
.DESCRIPTION
    Временные файлы и кэши с предпросмотром, фильтром по возрасту и честным подсчётом
    освобождённого места. Пользовательские документы не затрагиваются
#>

function Get-WuoCleanupTarget {
    <#
    .SYNOPSIS
        Список разрешённых к очистке расположений. Ничего вне этого списка не удаляется
    #>

    return @(
        @{ Id = "UserTemp";   Label = "Временные файлы пользователя"; Path = $env:TEMP;                                  MinAgeHours = 24; NeedsAdmin = $false },
        @{ Id = "WinTemp";    Label = "Временные файлы Windows";      Path = "$env:SystemRoot\Temp";                     MinAgeHours = 24; NeedsAdmin = $true },
        @{ Id = "WuCache";    Label = "Кэш загрузок Windows Update";  Path = "$env:SystemRoot\SoftwareDistribution\Download"; MinAgeHours = 0; NeedsAdmin = $true },
        @{ Id = "CrashDumps"; Label = "Дампы сбоев приложений";       Path = "$env:LOCALAPPDATA\CrashDumps";             MinAgeHours = 72; NeedsAdmin = $false },
        @{ Id = "WerReport";  Label = "Отчёты об ошибках (WER)";      Path = "$env:LOCALAPPDATA\Microsoft\Windows\WER";  MinAgeHours = 72; NeedsAdmin = $false },
        @{ Id = "ThumbCache"; Label = "Кэш эскизов проводника";       Path = "$env:LOCALAPPDATA\Microsoft\Windows\Explorer"; MinAgeHours = 0; NeedsAdmin = $false; Special = "thumb" }
    )
}

function Get-WuoFolderStat {
    <#
    .SYNOPSIS
        Размер и число файлов в каталоге (только файлы, каталоги не суммируются)
    #>

    param([string]$Path, [int]$MinAgeHours = 0, [string]$Filter = "*")

    $stat = @{ Bytes = [long]0; Files = 0; Exists = $false; Denied = $false }
    if ([string]::IsNullOrWhiteSpace($Path)) { return $stat }
    if (-not (Test-Path -LiteralPath $Path)) { return $stat }

    $stat.Exists = $true
    $cutoff = (Get-Date).AddHours(-$MinAgeHours)

    # Без этого предпросмотр показывал усечённый размер как полный:
    # ошибки доступа молча проглатывались
    $errs = @()
    try {
        Get-ChildItem -LiteralPath $Path -Filter $Filter -File -Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable errs |
            ForEach-Object {
                if ($MinAgeHours -gt 0 -and $_.LastWriteTime -gt $cutoff) { return }
                $stat.Bytes += [long]$_.Length
                $stat.Files++
            }
    }
    catch {
        $stat.Denied = $true
    }

    if (@($errs).Count -gt 0) { $stat.Denied = $true }

    return $stat
}

function Show-WuoCleanupPreview {
    <#
    .SYNOPSIS
        Предпросмотр: что и сколько будет удалено, без удаления
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         ПРЕДПРОСМОТР ОЧИСТКИ (ничего не удаляется)             ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    $total = [long]0

    Write-Host ""
    Write-Host ("{0,-34} {1,12} {2,9} {3}" -f "Расположение", "Размер(МБ)", "Файлов", "Условие") -ForegroundColor Yellow
    Write-Host ("-" * 78) -ForegroundColor Gray

    foreach ($t in Get-WuoCleanupTarget) {
        if ($t.Special -eq "thumb") {
            $stat = Get-WuoFolderStat -Path $t.Path -Filter "thumbcache_*.db"
            $cond = "нужен перезапуск проводника"
        }
        else {
            $stat = Get-WuoFolderStat -Path $t.Path -MinAgeHours $t.MinAgeHours
            $cond = if ($t.MinAgeHours -gt 0) { "старше $($t.MinAgeHours) ч" } else { "все файлы" }
        }

        if (-not $stat.Exists) {
            Write-Host ("{0,-34} {1,12} {2,9} {3}" -f $t.Label, "-", "-", "не найдено") -ForegroundColor Gray
            continue
        }

        $mb = [math]::Round($stat.Bytes / 1MB, 2)
        $total += $stat.Bytes

        $adminMark = if ($t.NeedsAdmin -and -not $script:IsAdmin) { " [нужен админ]" } else { "" }
        $deniedMark = if ($stat.Denied) { " [часть файлов недоступна, размер занижен]" } else { "" }
        $color = if ($mb -gt 500) { "Red" } elseif ($mb -gt 50) { "Yellow" } else { "White" }

        Write-Host ("{0,-34} {1,12} {2,9} {3}{4}{5}" -f $t.Label, $mb, $stat.Files, $cond, $adminMark, $deniedMark) -ForegroundColor $color
    }

    Write-Host ("-" * 78) -ForegroundColor Gray
    Write-Host ("{0,-34} {1,12}" -f "ИТОГО потенциально", [math]::Round($total / 1MB, 2)) -ForegroundColor Cyan

    Write-Host "`n[INFO] Часть файлов может быть занята процессами - они будут пропущены" -ForegroundColor Yellow
    Write-Host "[INFO] Фактически освобождённый объём считается по разнице до/после" -ForegroundColor Yellow
    Write-Host "[INFO] Корзина в этот список не входит - она очищается отдельно с подтверждением" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Clear-WuoTargetFile {
    <#
    .SYNOPSIS
        Удаление файлов одного расположения. Освобождение считается по разнице размеров
    #>

    param([Parameter(Mandatory=$true)][hashtable]$Target)

    Write-Host "`n[INFO] $($Target.Label)..." -ForegroundColor Cyan

    if ($Target.NeedsAdmin -and -not (Test-AdminRequired)) { return }
    if (-not (Test-Path -LiteralPath $Target.Path)) {
        Write-Host "[SKIP] Расположение отсутствует" -ForegroundColor Gray
        return
    }

    $filter = if ($Target.Special -eq "thumb") { "thumbcache_*.db" } else { "*" }

    if ($Target.Special -eq "thumb") {
        Write-Host "[WARNING] Файлы эскизов заблокированы проводником" -ForegroundColor Yellow
        Write-Host "[INFO] Для очистки нужен перезапуск проводника (закроются окна папок)" -ForegroundColor Yellow
    }

    # Замер «до» без фильтра возраста нужен для честного подсчёта освобождённого места.
    # Замер с фильтром - для сообщения «Найдено» и проверки, что удалять есть что
    $beforeAll = Get-WuoFolderStat -Path $Target.Path -Filter $filter
    $before = Get-WuoFolderStat -Path $Target.Path -Filter $filter -MinAgeHours $Target.MinAgeHours
    if ($beforeAll.Denied -or $before.Denied) {
        Write-Host "[WARNING] Часть файлов недоступна - показанный размер занижен" -ForegroundColor Yellow
    }
    if ($before.Files -eq 0) {
        Write-Host "[SKIP] Подходящих файлов нет" -ForegroundColor Gray
        return
    }

    Write-Host "  Найдено: $($before.Files) файлов, $([math]::Round($before.Bytes / 1MB, 2)) МБ" -ForegroundColor Gray

    if (Test-WuoDryRun) { return }
    if (-not (Confirm-WuoDangerousAction -Prompt "Удалить $($Target.Label)? (y/n)")) {
        Write-Host "[ОТМЕНА] Очистка отменена" -ForegroundColor Yellow
        return
    }

    $restartExplorer = ($Target.Special -eq "thumb")
    if ($restartExplorer) {
        try { Stop-Process -Name explorer -Force -ErrorAction Stop; Start-Sleep -Seconds 2 } catch {}
    }

    $deleted = 0
    $skipped = 0
    $cutoff = (Get-Date).AddHours(-$Target.MinAgeHours)

    try {
        Get-ChildItem -LiteralPath $Target.Path -Filter $filter -File -Recurse -Force -ErrorAction SilentlyContinue |
            ForEach-Object {
                if ($Target.MinAgeHours -gt 0 -and $_.LastWriteTime -gt $cutoff) { return }
                try {
                    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
                    $deleted++
                }
                catch { $skipped++ }
            }

        # Пустые подкаталоги во временных папках
        if ($Target.Special -ne "thumb") {
            Get-ChildItem -LiteralPath $Target.Path -Directory -Recurse -Force -ErrorAction SilentlyContinue |
                Sort-Object FullName -Descending |
                ForEach-Object {
                    try {
                        if (-not (Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue)) {
                            Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
                        }
                    }
                    catch {}
                }
        }
    }
    finally {
        if ($restartExplorer) {
            try { Start-Process explorer.exe -ErrorAction SilentlyContinue } catch {}
        }
    }

    $after = Get-WuoFolderStat -Path $Target.Path -Filter $filter
    $freedMB = [math]::Round(($beforeAll.Bytes - $after.Bytes) / 1MB, 2)
    if ($freedMB -lt 0) { $freedMB = 0 }

    Write-Host "[OK] Удалено файлов: $deleted | Пропущено (заняты/нет доступа): $skipped" -ForegroundColor Green
    Write-Host "[OK] Фактически освобождено: $freedMB МБ" -ForegroundColor Green

    Write-Log -Level "SUCCESS" -Module "Cleanup" -Operation "ClearTarget" -Status "SUCCESS" -Message "$($Target.Label): удалено $deleted, пропущено $skipped, освобождено $freedMB МБ"
}

function Clear-WuoUpdateCache {
    <#
    .SYNOPSIS
        Очистка кэша загрузок обновлений. Службы останавливаются временно и запускаются обратно
    #>

    Write-Host "`n[INFO] Кэш загрузок Windows Update..." -ForegroundColor Cyan

    if (-not (Test-AdminRequired)) { return }

    $path = "$env:SystemRoot\SoftwareDistribution\Download"
    if (-not (Test-Path $path)) {
        Write-Host "[SKIP] Папка кэша отсутствует" -ForegroundColor Gray
        return
    }

    $before = Get-WuoFolderStat -Path $path
    if ($before.Files -eq 0) {
        Write-Host "[SKIP] Кэш пуст" -ForegroundColor Gray
        return
    }

    Write-Host "  Найдено: $($before.Files) файлов, $([math]::Round($before.Bytes / 1MB, 2)) МБ" -ForegroundColor Gray
    Write-Host "[INFO] Уже установленные обновления не пострадают, при необходимости файлы скачаются заново" -ForegroundColor Yellow

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "Очистить кэш загрузок? (y/n)"
    if (-not $confirm) { return }

    # Запоминаем состояние служб, чтобы вернуть как было
    $serviceNames = @("wuauserv", "bits", "DoSvc")
    $serviceState = @{}
    $dependentRunning = @()
    foreach ($name in $serviceNames) {
        try {
            $svc = Get-Service -Name $name -ErrorAction Stop
            $serviceState[$name] = $svc.Status.ToString()
            # Stop-Service -Force остановит и зависимые службы - запоминаем их тоже
            foreach ($dep in @($svc.DependentServices)) {
                if ($dep.Status -eq 'Running' -and $serviceNames -notcontains $dep.Name) {
                    $dependentRunning += $dep.Name
                }
            }
        }
        catch { $serviceState[$name] = "Absent" }
    }
    $dependentRunning = @($dependentRunning | Select-Object -Unique)

    $stopFailed = $false
    try {
        foreach ($name in $serviceNames) {
            if ($serviceState[$name] -eq "Running") {
                try {
                    Stop-Service -Name $name -Force -ErrorAction Stop
                    # Stop-Service возвращается раньше фактической остановки:
                    # без ожидания файлы кэша остаются заблокированными
                    $svcObj = Get-Service -Name $name -ErrorAction SilentlyContinue
                    if ($svcObj) { $svcObj.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30)) }
                    Write-Host "  [INFO] Временно остановлена: $name" -ForegroundColor Gray
                }
                catch {
                    $stopFailed = $true
                    Write-Host "  [ПРЕДУПРЕЖДЕНИЕ] Не удалось остановить $name - часть файлов будет пропущена" -ForegroundColor Yellow
                }
            }
        }

        if ($stopFailed) {
            Write-Host "[ОШИБКА] Не все службы остановились - удаление кэша пропущено" -ForegroundColor Red
            return
        }

        $deleted = 0; $skipped = 0
        Get-ChildItem -LiteralPath $path -File -Recurse -Force -ErrorAction SilentlyContinue |
            ForEach-Object {
                try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; $deleted++ }
                catch { $skipped++ }
            }

        Get-ChildItem -LiteralPath $path -Directory -Force -ErrorAction SilentlyContinue |
            ForEach-Object { try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop } catch {} }

        $after = Get-WuoFolderStat -Path $path
        $freedMB = [math]::Round(($before.Bytes - $after.Bytes) / 1MB, 2)
        if ($freedMB -lt 0) { $freedMB = 0 }

        Write-Host "[OK] Удалено: $deleted | Пропущено: $skipped | Освобождено: $freedMB МБ" -ForegroundColor Green
        $logStatus = if ($skipped -gt 0 -or $deleted -eq 0) { "PARTIAL" } else { "SUCCESS" }
        Write-Log -Level $(if ($logStatus -eq "PARTIAL") { "WARNING" } else { "SUCCESS" }) -Module "Cleanup" -Operation "ClearUpdateCache" -Status $logStatus -Message "Удалено $deleted, пропущено $skipped, освобождено $freedMB МБ"
    }
    catch {
        Write-Host "[ОШИБКА] $($_.Exception.Message)" -ForegroundColor Red
        Write-Log -Level "ERROR" -Module "Cleanup" -Operation "ClearUpdateCache" -Status "FAILED" -Message $_.Exception.Message
    }
    finally {
        # Службы возвращаем в исходное состояние при любом исходе
        foreach ($name in $serviceNames) {
            if ($serviceState[$name] -eq "Running") {
                try {
                    $svcObj = Get-Service -Name $name -ErrorAction SilentlyContinue
                    if ($svcObj -and $svcObj.Status -eq 'Running') { continue }
                    Start-Service -Name $name -ErrorAction Stop
                    $svcObj = Get-Service -Name $name -ErrorAction SilentlyContinue
                    if ($svcObj) { $svcObj.WaitForStatus('Running', [TimeSpan]::FromSeconds(30)) }
                    Write-Host "  [OK] Служба запущена обратно: $name" -ForegroundColor Green
                }
                catch {
                    Write-Host "  [ОШИБКА] Не удалось запустить $name - запустите вручную через services.msc" -ForegroundColor Red
                }
            }
        }
        # Возвращаем зависимые службы, которые -Force остановил вместе с основными
        foreach ($name in $dependentRunning) {
            try {
                $svcObj = Get-Service -Name $name -ErrorAction SilentlyContinue
                if (-not $svcObj -or $svcObj.Status -eq 'Running') { continue }
                Start-Service -Name $name -ErrorAction Stop
                Write-Host "  [OK] Зависимая служба запущена обратно: $name" -ForegroundColor Green
            }
            catch { Write-Host "  [ОШИБКА] Не удалось запустить зависимую службу $name" -ForegroundColor Red }
        }
        Write-Host "[INFO] Тип запуска служб не изменялся, только временная остановка" -ForegroundColor Yellow
    }
}

function Clear-WuoDnsCache {
    Write-Host "`n[INFO] Очистка кэша DNS..." -ForegroundColor Cyan
    try {
        if (Get-Command Clear-DnsClientCache -ErrorAction SilentlyContinue) {
            Clear-DnsClientCache -ErrorAction Stop
        }
        else {
            $null = (ipconfig /flushdns) 2>&1
            if ($LASTEXITCODE -ne 0) { throw "ipconfig вернул код $LASTEXITCODE" }
        }
        Write-Host "[OK] Кэш DNS очищен" -ForegroundColor Green
        Write-Log -Level "SUCCESS" -Module "Cleanup" -Operation "ClearDnsCache" -Status "SUCCESS"
    }
    catch {
        Write-Host "[ОШИБКА] $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Clear-WuoRecycleBin {
    Write-Host "`n[INFO] Корзина" -ForegroundColor Cyan

    # Оценка содержимого через Shell COM (работает без прав администратора)
    $itemCount = 0
    try {
        $shell = New-Object -ComObject Shell.Application
        $bin = $shell.NameSpace(10)
        if ($bin) { $itemCount = @($bin.Items()).Count }
    }
    catch {}

    if ($itemCount -eq 0) {
        Write-Host "[INFO] Корзина пуста или содержимое недоступно" -ForegroundColor Yellow
    }
    else {
        Write-Host "  Объектов в корзине: $itemCount" -ForegroundColor White
    }

    Write-Host "[WARNING] Содержимое корзины будет удалено безвозвратно" -ForegroundColor Yellow
    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "Очистить корзину? (y/n)"
    if (-not $confirm) {
        Write-Host "[ОТМЕНА] Корзина не тронута" -ForegroundColor Yellow
        return
    }

    # ВАЖНО: Clear-RecycleBin без -DriveLetter очищает корзины ВСЕХ дисков,
    # включая съёмные. Поэтому чистим только локальные тома с буквой.
    $drives = @()
    try {
        $drives = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction Stop |
            Where-Object { $_.DeviceID -match '^[A-Za-z]:$' } |
            ForEach-Object { $_.DeviceID.Substring(0, 1) })
    }
    catch {}

    if ($drives.Count -eq 0) {
        Write-Host "[ОШИБКА] Не удалось определить локальные диски - очистка отменена" -ForegroundColor Red
        return
    }

    $cleared = 0
    $failed = 0
    $clearedLetters = @()
    foreach ($letter in $drives) {
        try {
            Clear-RecycleBin -DriveLetter $letter -Force -ErrorAction Stop
            $cleared++
            $clearedLetters += $letter
        }
        catch {
            # Пустая корзина на диске - это не ошибка, cmdlet просто ругается
            $failed++
        }
    }

    if ($cleared -gt 0) {
        Write-Host "[OK] Корзина очищена на дисках: $($clearedLetters -join ', ')" -ForegroundColor Green
        Write-Log -Level "SUCCESS" -Module "Cleanup" -Operation "ClearRecycleBin" -Status "SUCCESS" -Message "Объектов: $itemCount, диски: $($clearedLetters -join ',')"
    }
    elseif ($failed -gt 0) {
        Write-Host "[INFO] Корзина уже пуста или недоступна на дисках: $($drives -join ', ')" -ForegroundColor Yellow
    }
}

function Show-WuoDiskUsage {
    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         АНАЛИЗ ДИСКОВОГО ПРОСТРАНСТВА                          ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Write-Host "`n[Тома]" -ForegroundColor Yellow
    try {
        Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction Stop | ForEach-Object {
            $sizeGB = [math]::Round($_.Size / 1GB, 2)
            $freeGB = [math]::Round($_.FreeSpace / 1GB, 2)
            $used = if ($_.Size -gt 0) { [math]::Round((($_.Size - $_.FreeSpace) / $_.Size) * 100, 1) } else { 0 }
            $color = if ($used -gt 90) { "Red" } elseif ($used -gt 75) { "Yellow" } else { "Green" }
            Write-Host "  $($_.DeviceID) : $freeGB ГБ свободно из $sizeGB ГБ ($used% занято)" -ForegroundColor $color
        }
    }
    catch {
        Write-Host "  Данные томов недоступны" -ForegroundColor Gray
    }

    Write-Host "`n[Крупные служебные расположения]" -ForegroundColor Yellow
    $extra = @(
        @{ Label = "Хранилище компонентов WinSxS"; Path = "$env:SystemRoot\WinSxS"; Note = "не удалять вручную, только DISM" },
        @{ Label = "Кэш установок Windows";        Path = "$env:SystemRoot\Installer"; Note = "не удалять - сломает удаление программ" },
        @{ Label = "Журналы Windows";              Path = "$env:SystemRoot\Logs"; Note = "информационно" },
        @{ Label = "Файл гибернации";              Path = "$env:SystemDrive\hiberfil.sys"; Note = "управляется powercfg /h" },
        @{ Label = "Точки восстановления";         Path = "$env:SystemDrive\System Volume Information"; Note = "управляется защитой системы" }
    )

    foreach ($e in $extra) {
        $full = $e.Path
        if ($full -like "*\*" -and (Test-Path -LiteralPath $full -ErrorAction SilentlyContinue)) {
            try {
                $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
                if ($item.PSIsContainer) {
                    $stat = Get-WuoFolderStat -Path $full
                    Write-Host ("  {0,-34} {1,10} МБ   ({2})" -f $e.Label, [math]::Round($stat.Bytes / 1MB, 2), $e.Note) -ForegroundColor Gray
                }
                else {
                    Write-Host ("  {0,-34} {1,10} МБ   ({2})" -f $e.Label, [math]::Round($item.Length / 1MB, 2), $e.Note) -ForegroundColor Gray
                }
            }
            catch {
                Write-Host ("  {0,-34} {1,10}      ({2})" -f $e.Label, "нет доступа", $e.Note) -ForegroundColor Gray
            }
        }
        else {
            Write-Host ("  {0,-34} {1,10}      ({2})" -f $e.Label, "н/д", $e.Note) -ForegroundColor Gray
        }
    }

    Write-Host "`n[INFO] WinSxS и Installer программа не очищает - это системные компоненты" -ForegroundColor Yellow
    Write-Host "[INFO] Для WinSxS используйте DISM /Online /Cleanup-Image /StartComponentCleanup" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Invoke-SystemCleanup {
    <#
    .SYNOPSIS
        Пункт 11 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║              ОЧИСТКА СИСТЕМЫ                                   ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        Write-Host "`n  1. Предпросмотр (что и сколько можно освободить)" -ForegroundColor White
        Write-Host "  2. Временные файлы пользователя" -ForegroundColor White
        Write-Host "  3. Временные файлы Windows" -ForegroundColor White
        Write-Host "  4. Кэш загрузок Windows Update" -ForegroundColor White
        Write-Host "  5. Дампы сбоев и отчёты об ошибках" -ForegroundColor White
        Write-Host "  6. Кэш эскизов проводника" -ForegroundColor White
        Write-Host "  7. Кэш DNS" -ForegroundColor White
        Write-Host "  8. Корзина (отдельное подтверждение)" -ForegroundColor White
        Write-Host "  9. Безопасный набор: пункты 2,3,5,7" -ForegroundColor White
        Write-Host "  A. Анализ дискового пространства" -ForegroundColor White
        Write-Host "  0. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"
        $targets = Get-WuoCleanupTarget

        switch ($choice) {
            "1" { Show-WuoCleanupPreview }
            "2" { Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "UserTemp" }) }
            "3" { Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "WinTemp" }) }
            "4" { Clear-WuoUpdateCache }
            "5" {
                Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "CrashDumps" })
                Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "WerReport" })
            }
            "6" { Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "ThumbCache" }) }
            "7" { Clear-WuoDnsCache }
            "8" { Clear-WuoRecycleBin }
            "9" {
                Show-WuoCleanupPreview
                if (Test-WuoDryRun) { break }
                $confirm = Confirm-WuoDangerousAction -Prompt "`nВыполнить безопасный набор (без корзины и без кэша обновлений)? (y/n)"
                if (-not $confirm) { break }
                Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "UserTemp" })
                Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "WinTemp" })
                Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "CrashDumps" })
                Clear-WuoTargetFile -Target ($targets | Where-Object { $_.Id -eq "WerReport" })
                Clear-WuoDnsCache
                Write-Host "`n[OK] Безопасная очистка завершена" -ForegroundColor Green
            }
            "A" { Show-WuoDiskUsage }
            "a" { Show-WuoDiskUsage }
            "0" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

