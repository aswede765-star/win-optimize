<#
.SYNOPSIS
    Модуль управления службами
.DESCRIPTION
    Анализ служб, безопасное отключение необязательных, откат из бэкапа.
    Критические службы защищены жёстким списком на уровне функции изменения.
#>

# Службы, которые запрещено отключать (проверка внутри Set-WuoServiceStartupType)
$script:CriticalServices = @(
    # Безопасность
    "WinDefend", "WdNisSvc", "SecurityHealthService", "wscsvc", "Sense", "SgrmBroker",
    "MpsSvc", "BFE",
    # Обновление и обслуживание
    "wuauserv", "UsoSvc", "WaaSMedicSvc", "BITS", "DoSvc", "TrustedInstaller", "msiserver",
    # Ядро системы / RPC / питание
    "RpcSs", "RpcEptMapper", "DcomLaunch", "LSM", "Power", "PlugPlay", "BrokerInfrastructure",
    "SystemEventsBroker", "CoreMessagingRegistrar", "EventLog", "Schedule", "ProfSvc",
    "UserManager", "StateRepository", "TokenBroker", "TimeBrokerSvc",
    # Сеть и имена
    "Dhcp", "Dnscache", "nsi", "NlaSvc", "netprofm", "LanmanWorkstation", "LanmanServer",
    # Хранилище и WMI
    "StorSvc", "Winmgmt", "CryptSvc", "KeyIso",
    # Аудио и ввод
    "Audiosrv", "AudioEndpointBuilder",
    # Уведомления и оболочка
    "WpnService", "Themes", "ShellHWDetection"
)

# Необязательные службы. AutoSafe = можно отключать в автоматическом списке
$script:OptionalServices = @(
    @{ Name = "DiagTrack";          Desc = "Телеметрия и диагностика (Connected User Experiences)"; AutoSafe = $true;  Risk = "Низкий";  Note = "Отключение снижает отправку диагностических данных" },
    @{ Name = "dmwappushservice";   Desc = "WAP push-маршрутизация (телеметрия)";                   AutoSafe = $true;  Risk = "Низкий";  Note = "Связана со сбором данных" },
    @{ Name = "Fax";                Desc = "Служба факса";                                        AutoSafe = $true;  Risk = "Низкий";  Note = "Нужна только для факс-модема" },
    @{ Name = "RetailDemo";         Desc = "Демонстрационный режим магазина";                     AutoSafe = $true;  Risk = "Низкий";  Note = "Не используется на домашнем ПК" },
    @{ Name = "MapsBroker";         Desc = "Диспетчер загруженных карт";                          AutoSafe = $false; Risk = "Средний"; Note = "Ломает офлайн-карты в приложении 'Карты'" },
    @{ Name = "lfsvc";              Desc = "Служба геолокации";                                   AutoSafe = $false; Risk = "Средний"; Note = "Ломает геолокацию и 'Найти устройство'" },
    @{ Name = "TabletInputService"; Desc = "Сенсорная клавиатура и панель рукописного ввода";      AutoSafe = $false; Risk = "Средний"; Note = "Не отключать на устройствах с сенсором" },
    @{ Name = "WSearch";            Desc = "Индексация Windows Search";                           AutoSafe = $false; Risk = "Средний"; Note = "Поиск в проводнике и меню Пуск станет медленнее" },
    @{ Name = "SysMain";            Desc = "Superfetch / предзагрузка";                           AutoSafe = $false; Risk = "Средний"; Note = "На SSD выигрыш от отключения не доказан" },
    @{ Name = "WerSvc";             Desc = "Отчёты об ошибках Windows";                           AutoSafe = $false; Risk = "Средний"; Note = "Усложняет диагностику сбоев" },
    @{ Name = "wisvc";              Desc = "Служба Windows Insider";                              AutoSafe = $false; Risk = "Низкий";  Note = "Нужна только участникам Insider" }
)

function Get-WuoServiceSnapshot {
    <#
    .SYNOPSIS
        Снимок всех служб ОДНИМ запросом CIM (раньше было по запросу на службу)
    #>

    try {
        $cim = @(Get-CimInstance -ClassName Win32_Service -ErrorAction Stop)
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось получить список служб: $_" -ForegroundColor Red
        return @()
    }

    $snapshot = foreach ($s in $cim) {
        $startType = switch ($s.StartMode) {
            "Auto"     { "Automatic" }
            "Manual"   { "Manual" }
            "Disabled" { "Disabled" }
            default    { "Unknown" }
        }

        [pscustomobject]@{
            Name        = $s.Name
            DisplayName = if ($s.DisplayName) { $s.DisplayName } else { $s.Name }
            Description = $s.Description
            State       = $s.State
            StartMode   = $s.StartMode
            StartType   = $startType
            IsCritical  = ($script:CriticalServices -contains $s.Name)
        }
    }

    return @($snapshot | Sort-Object DisplayName)
}

function Set-WuoServiceStartupType {
    <#
    .SYNOPSIS
        Единственная точка изменения служб. Защищает критические службы
    #>

    param(
        [Parameter(Mandatory=$true)][string]$Name,
        [Parameter(Mandatory=$true)][ValidateSet("Automatic", "Manual", "Disabled")][string]$StartupType,
        [switch]$StopIfRunning
    )

    if ($script:CriticalServices -contains $Name) {
        Write-Host "[ЗАЩИТА] $Name - критическая служба, изменение запрещено" -ForegroundColor Red
        Write-Log -Level "WARNING" -Module "Services" -Operation "BlockedChange" -Status "BLOCKED" -Message "Попытка изменить критическую службу: $Name"
        return $false
    }

    if (-not (Test-AdminRequired)) { return $false }
    if (Test-WuoDryRun) { return $false }

    try {
        $svc = Get-Service -Name $Name -ErrorAction Stop

        if ($svc.StartType.ToString() -eq $StartupType) {
            Write-Host "[SKIP] $Name уже имеет тип запуска $StartupType" -ForegroundColor Gray
            return $true
        }

        Set-Service -Name $Name -StartupType $StartupType -ErrorAction Stop

        if ($StopIfRunning -and $svc.Status -eq 'Running') {
            # Не останавливаем, если есть работающие зависимые службы
            $dependents = @($svc.DependentServices | Where-Object { $_.Status -eq 'Running' })
            if ($dependents.Count -gt 0) {
                Write-Host "[INFO] $Name не остановлена: от неё зависят $($dependents.Name -join ', ')" -ForegroundColor Yellow
            }
            else {
                try {
                    Stop-Service -Name $Name -Force -ErrorAction Stop
                }
                catch {
                    # Тип запуска уже применён - это не полная ошибка операции
                    Write-Host "[WARNING] $Name : тип запуска изменён, но остановить службу не удалось" -ForegroundColor Yellow
                }
            }
        }

        Write-Log -Level "SUCCESS" -Module "Services" -Operation "SetStartupType" -Status "SUCCESS" -Message $Name -OriginalValue $svc.StartType.ToString() -NewValue $StartupType
        return $true
    }
    catch {
        Write-Log -Level "ERROR" -Module "Services" -Operation "SetStartupType" -Status "FAILED" -Message "$Name : $($_.Exception.Message)"
        Write-Host "[ОШИБКА] $Name : $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Invoke-ServicesManagement {
    <#
    .SYNOPSIS
        Пункт 9 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║              УПРАВЛЕНИЕ СЛУЖБАМИ                               ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        Write-Host "`n  1. Показать все службы" -ForegroundColor White
        Write-Host "  2. Показать только запущенные" -ForegroundColor White
        Write-Host "  3. Необязательные службы (с рекомендациями)" -ForegroundColor White
        Write-Host "  4. Отключить необязательные из авто-списка (с бэкапом)" -ForegroundColor White
        Write-Host "  5. Отключить одну службу вручную" -ForegroundColor White
        Write-Host "  6. Восстановить службы из бэкапа" -ForegroundColor White
        Write-Host "  7. Поиск службы" -ForegroundColor White
        Write-Host "  8. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Show-WuoServiceList -RunningOnly:$false }
            "2" { Show-WuoServiceList -RunningOnly:$true }
            "3" { Show-WuoOptionalService }
            "4" { Disable-WuoOptionalService }
            "5" { Set-WuoSingleService }
            "6" { Restore-WuoServiceFromBackup }
            "7" { Search-WuoService }
            "8" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

function Show-WuoServiceList {
    param([switch]$RunningOnly)

    Write-Host "`n[INFO] Загрузка списка служб..." -ForegroundColor Cyan
    $services = Get-WuoServiceSnapshot

    if ($services.Count -eq 0) { return }
    if ($RunningOnly) { $services = @($services | Where-Object { $_.State -eq 'Running' }) }

    Write-Host ""
    Write-Host ("{0,-38} {1,-10} {2,-10} {3}" -f "Служба", "Состояние", "Запуск", "Метка") -ForegroundColor Yellow
    Write-Host ("-" * 78) -ForegroundColor Gray

    foreach ($s in $services) {
        $name = if ($s.DisplayName.Length -gt 38) { $s.DisplayName.Substring(0, 36) + ".." } else { $s.DisplayName }
        $stateColor = if ($s.State -eq 'Running') { 'Green' } else { 'Gray' }
        $mark = if ($s.IsCritical) { "[КРИТИЧНАЯ]" } else { "" }

        Write-Host ("{0,-38} " -f $name) -ForegroundColor White -NoNewline
        Write-Host ("{0,-10} " -f $s.State) -ForegroundColor $stateColor -NoNewline
        Write-Host ("{0,-10} " -f $s.StartType) -ForegroundColor White -NoNewline
        Write-Host $mark -ForegroundColor Cyan
    }

    $criticalCount = @($services | Where-Object { $_.IsCritical }).Count
    Write-Host "`nВсего: $($services.Count) | Защищено от изменений: $criticalCount" -ForegroundColor Cyan
    Write-Host "[INFO] Automatic (Delayed Start) в Win32_Service не отличается от Automatic" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Show-WuoOptionalService {
    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║              НЕОБЯЗАТЕЛЬНЫЕ СЛУЖБЫ                             ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    $snapshot = Get-WuoServiceSnapshot
    $byName = @{}
    foreach ($s in $snapshot) { $byName[$s.Name] = $s }

    $n = 1
    foreach ($opt in $script:OptionalServices) {
        if (-not $byName.ContainsKey($opt.Name)) {
            Write-Host "`n  $n. $($opt.Name) - отсутствует в этой системе" -ForegroundColor Gray
            $n++
            continue
        }

        $s = $byName[$opt.Name]
        $autoMark = if ($opt.AutoSafe) { "[АВТО-СПИСОК]" } else { "[ТОЛЬКО ВРУЧНУЮ]" }
        $color = if ($opt.AutoSafe) { "Green" } else { "Yellow" }

        Write-Host "`n  $n. $($opt.Name) $autoMark" -ForegroundColor $color
        Write-Host "     $($opt.Desc)" -ForegroundColor White
        Write-Host "     Состояние: $($s.State) | Запуск: $($s.StartType) | Риск: $($opt.Risk)" -ForegroundColor Gray
        Write-Host "     $($opt.Note)" -ForegroundColor Gray
        $n++
    }

    Write-Host "`n[INFO] В авто-список входят только телеметрия и заведомо неиспользуемые компоненты" -ForegroundColor Yellow
    Write-Host "[INFO] SysMain / WSearch / геолокация автоматически НЕ отключаются" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Disable-WuoOptionalService {
    Write-Host "`n[INFO] Формирование списка для отключения..." -ForegroundColor Cyan

    $snapshot = Get-WuoServiceSnapshot
    $byName = @{}
    foreach ($s in $snapshot) { $byName[$s.Name] = $s }

    $targets = @()
    foreach ($opt in $script:OptionalServices) {
        if (-not $opt.AutoSafe) { continue }
        if (-not $byName.ContainsKey($opt.Name)) { continue }

        $s = $byName[$opt.Name]
        if ($s.StartType -eq 'Disabled') { continue }   # идемпотентность
        if ($script:CriticalServices -contains $opt.Name) { continue }

        $targets += $s
    }

    if ($targets.Count -eq 0) {
        Write-Host "[INFO] Все службы авто-списка уже отключены или отсутствуют" -ForegroundColor Yellow
        return
    }

    Write-Host "`nБудут отключены:" -ForegroundColor Yellow
    foreach ($t in $targets) {
        Write-Host "  - $($t.Name) ($($t.DisplayName)) : $($t.StartType) -> Disabled" -ForegroundColor White
    }

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "`nПродолжить? (y/n)"
    if (-not $confirm) {
        Write-Host "[ОТМЕНА] Операция отменена" -ForegroundColor Yellow
        return
    }

    $names = @($targets | ForEach-Object { $_.Name })
    $backup = Backup-Services -ServiceNames $names -Description "Службы авто-списка перед отключением"
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменения НЕ применяются" -ForegroundColor Red
        return
    }

    $ok = 0
    foreach ($t in $targets) {
        if (Set-WuoServiceStartupType -Name $t.Name -StartupType "Disabled" -StopIfRunning) {
            Write-Host "[OK] Отключена: $($t.Name)" -ForegroundColor Green
            $ok++
        }
    }

    Write-Host "`n[OK] Отключено служб: $ok из $($targets.Count)" -ForegroundColor Green
    Write-Host "[INFO] Бэкап: $backup" -ForegroundColor Yellow
    Write-Host "[INFO] Откат: пункт 6 этого меню или пункт 16 главного меню" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Set-WuoSingleService {
    $name = Read-Host "`nВведите точное имя службы (например MapsBroker)"
    if ([string]::IsNullOrWhiteSpace($name)) { return }

    $trimmedName = $name.Trim()
    $svc = @(Get-Service -Name $trimmedName -ErrorAction SilentlyContinue |
             Where-Object { $_.Name -ieq $trimmedName })
    if ($svc.Count -ne 1) {
        Write-Host "[ОШИБКА] Нужно ровно одно точное имя службы (без подстановочных знаков): $name" -ForegroundColor Red
        return
    }
    $svc = $svc[0]

    if ($script:CriticalServices -contains $svc.Name) {
        Write-Host "[ЗАЩИТА] $($svc.Name) - критическая служба, изменение запрещено" -ForegroundColor Red
        return
    }

    Write-Host "  Текущий тип запуска: $($svc.StartType) | Состояние: $($svc.Status)" -ForegroundColor White
    Write-Host "  1. Automatic  2. Manual  3. Disabled  0. Отмена" -ForegroundColor Yellow

    $choice = Read-Host "Выбор"
    $map = @{ "1" = "Automatic"; "2" = "Manual"; "3" = "Disabled" }
    if (-not $map.ContainsKey($choice)) { return }

    if (Test-WuoDryRun) { return }

    $backup = Backup-Services -ServiceNames @($svc.Name) -Description "Служба $($svc.Name) перед ручным изменением"
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return
    }

    Set-WuoServiceStartupType -Name $svc.Name -StartupType $map[$choice] | Out-Null
}

function Restore-WuoServiceFromBackup {
    <#
    .SYNOPSIS
        Откат служб строго из бэкапа (никакого blanket Manual)
    #>

    $backups = @(Get-BackupList -Category "services")

    if ($backups.Count -eq 0) {
        Write-Host "`n[INFO] Бэкапов служб нет - откатывать нечего" -ForegroundColor Yellow
        Write-Host "[INFO] Программа не выставляет тип запуска 'наугад'" -ForegroundColor Yellow
        return
    }

    Write-Host "`nДоступные бэкапы служб:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $backups.Count; $i++) {
        Write-Host "  $($i + 1). $($backups[$i].Timestamp) - $($backups[$i].Description)" -ForegroundColor White
    }

    $choice = Read-Host "`nНомер (0 - отмена)"
    $index = 0
    if (-not [int]::TryParse($choice, [ref]$index)) { Write-Host "[ОШИБКА] Нужно число" -ForegroundColor Red; return }
    if ($index -eq 0) { return }
    if ($index -lt 1 -or $index -gt $backups.Count) { Write-Host "[ОШИБКА] Неверный номер" -ForegroundColor Red; return }

    Restore-FromBackup -BackupPath $backups[$index - 1].FilePath | Out-Null

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Search-WuoService {
    $query = Read-Host "`nЧасть имени или описания службы"
    if ([string]::IsNullOrWhiteSpace($query)) { return }

    $q = $query.Trim()
    $snapshot = Get-WuoServiceSnapshot
    $found = @($snapshot | Where-Object { $_.Name -like "*$q*" -or $_.DisplayName -like "*$q*" -or $_.Description -like "*$q*" })

    if ($found.Count -eq 0) {
        Write-Host "[INFO] Ничего не найдено" -ForegroundColor Yellow
        return
    }

    foreach ($s in $found) {
        Write-Host "`nИмя:         $($s.Name)" -ForegroundColor Yellow
        Write-Host "Отображение: $($s.DisplayName)" -ForegroundColor White
        Write-Host "Состояние:   $($s.State) | Запуск: $($s.StartType)" -ForegroundColor White
        if ($s.Description) { Write-Host "Описание:    $($s.Description)" -ForegroundColor Gray }
        if ($s.IsCritical) { Write-Host "[КРИТИЧНАЯ - ИЗМЕНЕНИЕ ЗАПРЕЩЕНО]" -ForegroundColor Cyan }
        Write-Host ("-" * 60) -ForegroundColor Gray
    }

    Write-Host "`nНайдено: $($found.Count)" -ForegroundColor Cyan
    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

