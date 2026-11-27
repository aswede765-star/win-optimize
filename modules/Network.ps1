<#
.SYNOPSIS
    Модуль сетевой диагностики и настройки DNS
.DESCRIPTION
    Показ конфигурации, смена DNS на выбранных адаптерах, очистка кэшей, проверка связи.
    Без TCP-твиков и без отключения сетевых механизмов безопасности
#>

$script:KnownDnsProvider = @(
    @{ Name = "Google";     Primary = "8.8.8.8";        Secondary = "8.8.4.4";        Note = "Публичный DNS Google" },
    @{ Name = "Cloudflare"; Primary = "1.1.1.1";        Secondary = "1.0.0.1";        Note = "Публичный DNS Cloudflare" },
    @{ Name = "Quad9";      Primary = "9.9.9.9";        Secondary = "149.112.112.112"; Note = "DNS с блокировкой известных вредоносных доменов" },
    @{ Name = "OpenDNS";    Primary = "208.67.222.222"; Secondary = "208.67.220.220"; Note = "Публичный DNS Cisco" },
    @{ Name = "Yandex";     Primary = "77.88.8.8";      Secondary = "77.88.8.1";      Note = "Публичный DNS Yandex" }
)

function Get-WuoNetAdapter {
    <#
    .SYNOPSIS
        Активные адаптеры. Fallback на WMI, если модуль NetAdapter недоступен
    #>

    if (Get-Command Get-NetAdapter -ErrorAction SilentlyContinue) {
        try {
            return @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })
        }
        catch {}
    }

    try {
        $wmi = @(Get-CimInstance -ClassName Win32_NetworkAdapter -Filter "NetConnectionStatus=2" -ErrorAction Stop)
        return @($wmi | ForEach-Object {
            [pscustomobject]@{
                Name                 = $_.NetConnectionID
                InterfaceDescription = $_.Name
                InterfaceIndex       = [int]$_.InterfaceIndex
                InterfaceGuid        = $_.GUID
                MacAddress           = $_.MACAddress
                LinkSpeed            = "н/д"
                Status               = "Up"
            }
        })
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось получить список адаптеров: $_" -ForegroundColor Red
        return @()
    }
}

function Get-WuoDnsState {
    <#
    .SYNOPSIS
        DNS по адаптеру. Признак "получен от DHCP" берём из реестра (NameServer пуст = DHCP)
    #>

    param([Parameter(Mandatory=$true)]$Adapter)

    $state = @{
        InterfaceIndex = [int]$Adapter.InterfaceIndex
        InterfaceAlias = $Adapter.Name
        InterfaceGuid  = $Adapter.InterfaceGuid
        ServerAddresses = @()
        NameServer     = ""
        IsDhcp         = $true
    }

    try {
        $dns = Get-DnsClientServerAddress -InterfaceIndex $Adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop
        if ($dns -and $dns.ServerAddresses) { $state.ServerAddresses = @($dns.ServerAddresses) }
    }
    catch {}

    if ($Adapter.InterfaceGuid) {
        $path = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($Adapter.InterfaceGuid)"
        try {
            $props = Get-ItemProperty -Path $path -ErrorAction Stop
            $raw = [string]$props.NameServer
            $state.NameServer = $raw
            $state.IsDhcp = [string]::IsNullOrWhiteSpace($raw)
        }
        catch {
            # При недоступном реестре считаем DHCP только если адресов нет вообще
            $state.IsDhcp = ($state.ServerAddresses.Count -eq 0)
        }
    }

    return $state
}

function Show-WuoNetworkInfo {
    Write-Host "`n[INFO] Сбор сетевой конфигурации..." -ForegroundColor Cyan

    $adapters = @(Get-WuoNetAdapter)
    if ($adapters.Count -eq 0) {
        Write-Host "[INFO] Активные сетевые адаптеры не найдены" -ForegroundColor Yellow
        return
    }

    foreach ($a in $adapters) {
        Write-Host "`nАдаптер: $($a.Name)" -ForegroundColor Yellow
        Write-Host "  Описание:   $($a.InterfaceDescription)" -ForegroundColor White
        Write-Host "  Индекс:     $($a.InterfaceIndex)" -ForegroundColor Gray
        Write-Host "  MAC:        $($a.MacAddress)" -ForegroundColor White
        Write-Host "  Скорость:   $($a.LinkSpeed)" -ForegroundColor White

        try {
            $cfg = Get-NetIPConfiguration -InterfaceIndex $a.InterfaceIndex -ErrorAction Stop
            if ($cfg.IPv4Address) {
                Write-Host "  IPv4:       $(($cfg.IPv4Address | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join ', ')" -ForegroundColor White
            }
            if ($cfg.IPv6Address) {
                Write-Host "  IPv6:       $(($cfg.IPv6Address | ForEach-Object { $_.IPAddress }) -join ', ')" -ForegroundColor Gray
            }
            if ($cfg.IPv4DefaultGateway) {
                Write-Host "  Шлюз:       $(($cfg.IPv4DefaultGateway | ForEach-Object { $_.NextHop }) -join ', ')" -ForegroundColor White
            }
        }
        catch {
            Write-Host "  IP-конфигурация недоступна" -ForegroundColor Gray
        }

        $dns = Get-WuoDnsState -Adapter $a
        $source = if ($dns.IsDhcp) { "получены от DHCP (автоматически)" } else { "заданы вручную" }
        Write-Host "  DNS IPv4:   $(if ($dns.ServerAddresses.Count -gt 0) { $dns.ServerAddresses -join ', ' } else { 'нет данных' })" -ForegroundColor White
        Write-Host "  Источник:   $source" -ForegroundColor Gray
    }

    Write-Host "`n[INFO] Программа не меняет TCP-параметры (autotuning, RSS, chimney и прочее)" -ForegroundColor Yellow
    Write-Host "[INFO] Брандмауэр и сетевые механизмы безопасности не отключаются" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Select-WuoNetAdapter {
    <#
    .SYNOPSIS
        Выбор адаптера пользователем. Никогда не применяем ко всем молча
    #>

    $adapters = @(Get-WuoNetAdapter)
    if ($adapters.Count -eq 0) {
        Write-Host "[ОШИБКА] Активные адаптеры не найдены" -ForegroundColor Red
        return $null
    }

    Write-Host "`nАктивные адаптеры:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $adapters.Count; $i++) {
        $dns = Get-WuoDnsState -Adapter $adapters[$i]
        $current = if ($dns.ServerAddresses.Count -gt 0) { $dns.ServerAddresses -join ', ' } else { "нет данных" }
        Write-Host "  $($i + 1). $($adapters[$i].Name) [$current]" -ForegroundColor White
    }
    Write-Host "  A. Все перечисленные адаптеры" -ForegroundColor Yellow
    Write-Host "  0. Отмена" -ForegroundColor Gray

    $choice = Read-Host "`nВыбор"
    if ($choice -eq '0' -or [string]::IsNullOrWhiteSpace($choice)) { return $null }

    if ($choice -eq 'A') {
        Write-Host "[WARNING] Среди адаптеров могут быть VPN и виртуальные - смена DNS затронет и их" -ForegroundColor Yellow
        return $adapters
    }

    $index = 0
    if (-not [int]::TryParse($choice, [ref]$index)) { Write-Host "[ОШИБКА] Нужно число" -ForegroundColor Red; return $null }
    if ($index -lt 1 -or $index -gt $adapters.Count) { Write-Host "[ОШИБКА] Неверный номер" -ForegroundColor Red; return $null }

    return @($adapters[$index - 1])
}

function Set-WuoDnsProvider {
    <#
    .SYNOPSIS
        Смена DNS на выбранных адаптерах с бэкапом и проверкой идемпотентности
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║              ВЫБОР DNS-ПРОВАЙДЕРА                              ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    if (-not (Test-AdminRequired)) { return }

    for ($i = 0; $i -lt $script:KnownDnsProvider.Count; $i++) {
        $p = $script:KnownDnsProvider[$i]
        Write-Host "`n  $($i + 1). $($p.Name) - $($p.Primary), $($p.Secondary)" -ForegroundColor White
        Write-Host "     $($p.Note)" -ForegroundColor Gray
    }
    Write-Host "`n  0. Отмена" -ForegroundColor Gray

    $choice = Read-Host "`nВыбор провайдера"
    $index = 0
    if (-not [int]::TryParse($choice, [ref]$index)) { return }
    if ($index -lt 1 -or $index -gt $script:KnownDnsProvider.Count) { return }

    $provider = $script:KnownDnsProvider[$index - 1]
    $addresses = @($provider.Primary, $provider.Secondary)

    $adapters = Select-WuoNetAdapter
    if (-not $adapters) { return }

    # Готовим бэкап и список реально изменяемых адаптеров
    $backupData = @()
    $targets = @()

    foreach ($a in $adapters) {
        $state = Get-WuoDnsState -Adapter $a
        $backupData += @{
            InterfaceIndex = $state.InterfaceIndex
            InterfaceAlias = $state.InterfaceAlias
            DNSServers     = ($state.ServerAddresses -join ",")
            NameServerRaw  = $state.NameServer
            WasDhcp        = $state.IsDhcp
        }

        $same = ($state.ServerAddresses.Count -eq $addresses.Count)
        if ($same) {
            for ($i = 0; $i -lt $addresses.Count; $i++) {
                if ($state.ServerAddresses[$i] -ne $addresses[$i]) { $same = $false; break }
            }
        }

        if ($same -and -not $state.IsDhcp) {
            Write-Host "[SKIP] $($a.Name): уже используется $($provider.Name)" -ForegroundColor Gray
            continue
        }
        $targets += $a
    }

    if ($targets.Count -eq 0) {
        Write-Host "`n[INFO] Изменения не требуются" -ForegroundColor Yellow
        return
    }

    Write-Host "`nБудет применено:" -ForegroundColor Yellow
    foreach ($t in $targets) { Write-Host "  - $($t.Name) -> $($addresses -join ', ')" -ForegroundColor White }

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "`nПродолжить? (y/n)"
    if (-not $confirm) { return }

    $backup = New-Backup -Category "network" -Description "DNS перед сменой на $($provider.Name)" -Data $backupData
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменения НЕ применяются" -ForegroundColor Red
        return
    }

    $ok = 0
    foreach ($a in $targets) {
        try {
            Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ServerAddresses $addresses -ErrorAction Stop
            Write-Host "[OK] $($a.Name): DNS $($addresses -join ', ')" -ForegroundColor Green
            Write-Log -Level "SUCCESS" -Module "Network" -Operation "SetDns" -Status "SUCCESS" -Message $a.Name -NewValue ($addresses -join ',')
            $ok++
        }
        catch {
            Write-Host "[ОШИБКА] $($a.Name): $($_.Exception.Message)" -ForegroundColor Red
            Write-Log -Level "ERROR" -Module "Network" -Operation "SetDns" -Status "FAILED" -Message "$($a.Name): $($_.Exception.Message)"
        }
    }

    Write-Host "`n[OK] Изменено адаптеров: $ok из $($targets.Count)" -ForegroundColor Green
    Write-Host "[INFO] Меняются только DNS IPv4. DNS IPv6 остаётся прежним" -ForegroundColor Yellow
    Write-Host "[INFO] Рекомендуется очистить кэш DNS (пункт 4 меню сети)" -ForegroundColor Yellow
    Write-Host "[INFO] Откат: пункт 16 главного меню, бэкап категории network" -ForegroundColor Yellow
}

function Restore-WuoDnsAuto {
    Write-Host "`n[INFO] Возврат DNS к автоматическому получению (DHCP)" -ForegroundColor Cyan

    if (-not (Test-AdminRequired)) { return }

    $adapters = Select-WuoNetAdapter
    if (-not $adapters) { return }

    $backupData = @()
    foreach ($a in $adapters) {
        $state = Get-WuoDnsState -Adapter $a
        $backupData += @{
            InterfaceIndex = $state.InterfaceIndex
            InterfaceAlias = $state.InterfaceAlias
            DNSServers     = ($state.ServerAddresses -join ",")
            NameServerRaw  = $state.NameServer
            WasDhcp        = $state.IsDhcp
        }
    }

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "Сбросить DNS на выбранных адаптерах? (y/n)"
    if (-not $confirm) { return }

    $backup = New-Backup -Category "network" -Description "DNS перед сбросом на DHCP" -Data $backupData
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменения НЕ применяются" -ForegroundColor Red
        return
    }

    $ok = 0; $failed = 0
    foreach ($a in $adapters) {
        try {
            Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ResetServerAddresses -ErrorAction Stop
            Write-Host "[OK] $($a.Name): DNS от DHCP" -ForegroundColor Green
            $ok++
        }
        catch {
            Write-Host "[ОШИБКА] $($a.Name): $($_.Exception.Message)" -ForegroundColor Red
            $failed++
        }
    }

    $status = if ($failed -eq 0) { "SUCCESS" } else { "PARTIAL" }
    Write-Log -Level $(if ($failed -eq 0) { "SUCCESS" } else { "WARNING" }) -Module "Network" -Operation "ResetDns" -Status $status -Message "Успешно: $ok, ошибок: $failed"
}

function Clear-WuoNetCache {
    Write-Host "`n[INFO] Очистка сетевых кэшей..." -ForegroundColor Cyan

    # Кэш DNS - работает без прав администратора
    try {
        if (Get-Command Clear-DnsClientCache -ErrorAction SilentlyContinue) {
            Clear-DnsClientCache -ErrorAction Stop
            Write-Host "  [OK] Кэш DNS очищен" -ForegroundColor Green
        }
        else {
            $out = (ipconfig /flushdns) 2>&1
            if ($LASTEXITCODE -eq 0) { Write-Host "  [OK] Кэш DNS очищен (ipconfig)" -ForegroundColor Green }
            else { Write-Host "  [ОШИБКА] ipconfig вернул код $LASTEXITCODE" -ForegroundColor Red }
        }
    }
    catch {
        Write-Host "  [ОШИБКА] Кэш DNS: $($_.Exception.Message)" -ForegroundColor Red
    }

    # ARP - требует администратора
    if ($script:IsAdmin) {
        try {
            $out = (arp -d *) 2>&1
            if ($LASTEXITCODE -eq 0) { Write-Host "  [OK] Кэш ARP очищен" -ForegroundColor Green }
            else { Write-Host "  [SKIP] ARP: команда вернула код $LASTEXITCODE" -ForegroundColor Yellow }
        }
        catch { Write-Host "  [SKIP] ARP недоступен" -ForegroundColor Yellow }

        try {
            $out = (nbtstat -R) 2>&1
            if ($LASTEXITCODE -eq 0) { Write-Host "  [OK] Кэш NetBIOS очищен" -ForegroundColor Green }
            else { Write-Host "  [SKIP] NetBIOS: команда вернула код $LASTEXITCODE" -ForegroundColor Yellow }
        }
        catch { Write-Host "  [SKIP] NetBIOS недоступен" -ForegroundColor Yellow }
    }
    else {
        Write-Host "  [SKIP] ARP и NetBIOS требуют прав администратора" -ForegroundColor Yellow
    }

    Write-Host "`n[INFO] Сброс Winsock и TCP/IP не выполняется - это ломает сетевые компоненты" -ForegroundColor Yellow
    Write-Log -Level "SUCCESS" -Module "Network" -Operation "FlushCache" -Status "SUCCESS"
}

function Test-WuoNetwork {
    <#
    .SYNOPSIS
        Проверка связи без разбора локализованного вывода ping
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         ДИАГНОСТИКА СЕТЕВОГО ПОДКЛЮЧЕНИЯ                       ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    # Шлюз
    $gateway = $null
    try {
        $gateway = (Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter "IPEnabled=True" -ErrorAction Stop |
                    Where-Object { $_.DefaultIPGateway } |
                    ForEach-Object { $_.DefaultIPGateway[0] } |
                    Select-Object -First 1)
    }
    catch {}

    $targets = @()
    if ($gateway) { $targets += @{ Label = "Шлюз $gateway"; Host = $gateway } }
    else { Write-Host "`n[INFO] Шлюз по умолчанию не определён" -ForegroundColor Yellow }

    $targets += @{ Label = "Cloudflare DNS"; Host = "1.1.1.1" }
    $targets += @{ Label = "Google DNS";     Host = "8.8.8.8" }

    Write-Host ""
    foreach ($t in $targets) {
        Write-Host "  Проверка $($t.Label) ($($t.Host))..." -ForegroundColor Gray -NoNewline
        try {
            $reachable = Test-Connection -ComputerName $t.Host -Count 2 -Quiet -ErrorAction Stop
            if ($reachable) { Write-Host " [OK] есть ответ" -ForegroundColor Green }
            else { Write-Host " [НЕТ ОТВЕТА]" -ForegroundColor Red }
        }
        catch {
            Write-Host " [ОШИБКА проверки]" -ForegroundColor Red
        }
    }

    # Проверка разрешения имён (отдельно от ICMP - провайдер может резать ping)
    Write-Host "`n  Проверка DNS-разрешения имен..." -ForegroundColor Gray
    $names = @("microsoft.com", "cloudflare.com")
    foreach ($name in $names) {
        try {
            if (Get-Command Resolve-DnsName -ErrorAction SilentlyContinue) {
                $r = Resolve-DnsName -Name $name -Type A -DnsOnly -QuickTimeout -ErrorAction Stop
                if ($r) { Write-Host "    $name -> OK" -ForegroundColor Green }
            }
            else {
                $r = [System.Net.Dns]::GetHostAddresses($name)
                if ($r.Count -gt 0) { Write-Host "    $name -> OK" -ForegroundColor Green }
            }
        }
        catch {
            Write-Host "    $name -> не разрешается" -ForegroundColor Red
        }
    }

    Write-Host "`n[INFO] Отсутствие ответа на ping не всегда означает отсутствие интернета:" -ForegroundColor Yellow
    Write-Host "       ICMP может блокироваться провайдером или брандмауэром" -ForegroundColor Yellow

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Invoke-NetworkOptimization {
    <#
    .SYNOPSIS
        Пункт 8 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║              СЕТЬ И DNS                                        ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        Write-Host "`n  1. Показать сетевую конфигурацию" -ForegroundColor White
        Write-Host "  2. Сменить DNS-провайдера (выбор адаптера)" -ForegroundColor White
        Write-Host "  3. Вернуть DNS от DHCP" -ForegroundColor White
        Write-Host "  4. Очистить кэши DNS / ARP / NetBIOS" -ForegroundColor White
        Write-Host "  5. Диагностика подключения" -ForegroundColor White
        Write-Host "  6. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Show-WuoNetworkInfo }
            "2" { Set-WuoDnsProvider }
            "3" { Restore-WuoDnsAuto }
            "4" { Clear-WuoNetCache }
            "5" { Test-WuoNetwork }
            "6" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

