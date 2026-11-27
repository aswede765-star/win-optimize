$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root = Split-Path -Parent $PSCommandPath
$script:RootPath = $root
$script:Version = '1.5.0'
$script:CurrentProfile = 'SAFE'
$script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $script:IsAdmin) {
    Write-Host '[ERROR] Run Apply-NetworkFix.bat as Administrator' -ForegroundColor Red
    exit 1
}

try {
    $script:Config = Get-Content (Join-Path $root 'config\settings.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
}
catch {
    Write-Host "[ERROR] Cannot read config/settings.json: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
if (-not $script:Config.safety -or -not $script:Config.backup -or -not $script:Config.logging) {
    Write-Host '[ERROR] Config is incomplete. Restore it from backups\config_history or reset settings.' -ForegroundColor Red
    exit 1
}
if ($script:Config.safety.dryRunMode) {
    Write-Host '[ERROR] Dry Run is enabled in settings - disable it (menu 18) and run again.' -ForegroundColor Red
    exit 1
}
# This helper is non-interactive: confirmations are disabled only in this process.
$script:Config.safety.confirmDangerousOperations = $false

foreach ($m in @('Logging.ps1','Restore.ps1','Performance.ps1','Network.ps1','Cleanup.ps1')) {
    . (Join-Path $root "modules\$m") 6>$null
}
Initialize-Logging 6>$null

Write-Host ''
Write-Host '=== DNS ===' -ForegroundColor Cyan
$adapters = @(Get-WuoNetAdapter)
if ($adapters.Count -eq 0) {
    Write-Host '[ERROR] No active network adapter found' -ForegroundColor Red
}
elseif ($adapters.Count -eq 1) {
    $adapter = $adapters[0]
    Write-Host "Adapter: $($adapter.Name) (only active one)"
}
else {
    $adapter = $adapters | Where-Object { $_.Name -match 'Ethernet|Wi-Fi|Wireless|Подключение по локальной сети|Беспроводная' } | Select-Object -First 1
    if (-not $adapter) {
        Write-Host '[ERROR] Several active adapters, cannot choose automatically:' -ForegroundColor Red
        $adapters | ForEach-Object { Write-Host "  $($_.Name)" }
        exit 1
    }
}
if ($adapter) {
    $state = Get-WuoDnsState -Adapter $adapter
    Write-Host "Adapter: $($adapter.Name)"
    Write-Host "Before: $($state.ServerAddresses -join ', ') | DHCP=$($state.IsDhcp)"

    $backupData = @(@{
        InterfaceIndex = $state.InterfaceIndex
        InterfaceAlias = $state.InterfaceAlias
        DNSServers     = ($state.ServerAddresses -join ',')
        NameServerRaw  = $state.NameServer
        WasDhcp        = $state.IsDhcp
    })
    $backup = New-Backup -Category 'network' -Description 'DNS before Apply-NetworkFix' -Data $backupData 6>$null
    if (-not $backup) {
        Write-Host '[ERROR] Backup failed - DNS not changed' -ForegroundColor Red
    }
    else {
        try {
            Set-DnsClientServerAddress -InterfaceIndex $state.InterfaceIndex -ServerAddresses @('1.1.1.1','8.8.8.8') -ErrorAction Stop
            Clear-DnsClientCache -ErrorAction SilentlyContinue
            $now = (Get-DnsClientServerAddress -InterfaceIndex $state.InterfaceIndex -AddressFamily IPv4).ServerAddresses
            Write-Host "After:  $($now -join ', ')" -ForegroundColor Green

            $sw = [Diagnostics.Stopwatch]::StartNew()
            $null = Resolve-DnsName www.google.com -Type A -ErrorAction SilentlyContinue
            $sw.Stop()
            Write-Host "Resolve www.google.com: $($sw.ElapsedMilliseconds) ms" -ForegroundColor Green
        }
        catch {
            Write-Host "[ERROR] DNS failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

Write-Host ''
Write-Host '=== Windows Update cache ===' -ForegroundColor Cyan
$t = @(Get-WuoCleanupTarget | Where-Object { $_.Id -eq 'WuCache' })[0]
if (-not $t) {
    Write-Host '[ERROR] WuCache cleanup target not found' -ForegroundColor Red
}
else {
    $before = Get-WuoFolderStat -Path $t.Path -MinAgeHours $t.MinAgeHours
    Write-Host "Before: $([math]::Round($before.Bytes/1MB,1)) MB"
    Clear-WuoTargetFile -Target $t
    $after = Get-WuoFolderStat -Path $t.Path -MinAgeHours $t.MinAgeHours
    $color = if ($after.Bytes -lt $before.Bytes) { 'Green' } else { 'Yellow' }
    Write-Host "After:  $([math]::Round($after.Bytes/1MB,1)) MB" -ForegroundColor $color
}

Write-Host ''
Write-Host 'Restore: main menu -> 16 -> category network' -ForegroundColor Yellow
Write-Host 'Done.' -ForegroundColor Green
