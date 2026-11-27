#Requires -Version 5.1
<#
.SYNOPSIS
    Мастер: все исправления одной командой
.DESCRIPTION
    1) удаление инфекции, 2) DNS + кэш WU, 3) очистка Temp,
    4) визуальные эффекты, 5) проверка состояния, 6) автотест.
    Запускается только через Full-Auto-Fix.bat (с правами администратора).
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSCommandPath
$logDir = Join-Path $root 'logs'
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$logFile = Join-Path $logDir 'full_autofix_result.txt'

Start-Transcript -Path $logFile -Force | Out-Null

function Write-Step {
    param([string]$Text)
    Write-Host "`n========== $Text ==========" -ForegroundColor Cyan
}

$script:RootPath = $root
$script:Version = '1.5.0'
$script:CurrentProfile = 'SAFE'
$script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $script:IsAdmin) {
    Write-Host '[ERROR] Administrator rights required. Use Full-Auto-Fix.bat' -ForegroundColor Red
    Stop-Transcript | Out-Null
    exit 1
}

try {
    $script:Config = Get-Content (Join-Path $root 'config\settings.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
}
catch {
    Write-Host "[ERROR] Cannot read config: $($_.Exception.Message)" -ForegroundColor Red
    Stop-Transcript | Out-Null
    exit 1
}
if ($script:Config.safety.dryRunMode) {
    Write-Host '[ERROR] Dry Run is enabled (menu 18 -> 5). Disable it and run again.' -ForegroundColor Red
    Stop-Transcript | Out-Null
    exit 1
}
# Non-interactive helper: no prompts, settings file is not modified
$script:Config.safety.confirmDangerousOperations = $false

foreach ($m in @('Logging.ps1','Restore.ps1','Performance.ps1','Network.ps1','Cleanup.ps1')) {
    . (Join-Path $root "modules\$m") 6>$null
}
Initialize-Logging 6>$null

# ---------------------------------------------------------------- 1
Write-Step '1/6 Remove infection'
$evilDir = 'C:\ProgramData\Windows\Microsoft'
$evilTasks = @('ScheduledDef','ProgramDataUpdate','SvcRestartTaskWindowsLogins')

foreach ($name in $evilTasks) {
    $t = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if (-not $t) { "TASK $name : absent"; continue }
    try {
        Unregister-ScheduledTask -TaskName $name -TaskPath $t.TaskPath -Confirm:$false -ErrorAction Stop
        "TASK $name : removed"
    }
    catch { "TASK $name : FAILED $($_.Exception.Message)" }
}

$evilProcs = @(Get-CimInstance Win32_Process -Filter "Name = 'RuntimeBroker.exe'" -ErrorAction SilentlyContinue |
    Where-Object { -not $_.ExecutablePath -or $_.ExecutablePath -like 'C:\ProgramData\Windows\Microsoft\*' })
foreach ($p in $evilProcs) {
    try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop; "PROCESS $($p.ProcessId) stopped" }
    catch { "PROCESS $($p.ProcessId) : FAILED $($_.Exception.Message)" }
}

if (Test-Path -LiteralPath $evilDir) {
    $item = Get-Item -LiteralPath $evilDir -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        '[ERROR] Evil directory is a reparse point - refusing recursive delete'
    }
    else {
        try { Remove-Item -LiteralPath $evilDir -Recurse -Force -ErrorAction Stop; 'EVIL FILE TREE removed' }
        catch { "EVIL FILE TREE : FAILED $($_.Exception.Message)" }
    }
}
else { 'EVIL FILE TREE : already absent' }

# ---------------------------------------------------------------- 2
Write-Step '2/6 DNS and Windows Update cache'
$adapters = @(Get-WuoNetAdapter)
$adapter = $null
if ($adapters.Count -eq 1) { $adapter = $adapters[0] }
elseif ($adapters.Count -gt 1) {
    $adapter = $adapters | Where-Object { $_.Name -match 'Ethernet|Wi-Fi|Wireless|Подключение по локальной сети|Беспроводная' } | Select-Object -First 1
}
if (-not $adapter) {
    '[ERROR] Cannot choose network adapter automatically'
}
else {
    $state = Get-WuoDnsState -Adapter $adapter
    "Adapter: $($adapter.Name)"
    "DNS before: $($state.ServerAddresses -join ', ') | DHCP=$($state.IsDhcp)"
    $backupData = @(@{
        InterfaceIndex = $state.InterfaceIndex
        InterfaceAlias = $state.InterfaceAlias
        DNSServers     = ($state.ServerAddresses -join ',')
        NameServerRaw  = $state.NameServer
        WasDhcp        = $state.IsDhcp
    })
    $backup = New-Backup -Category 'network' -Description 'DNS before Full-Auto-Fix' -Data $backupData 6>$null
    if (-not $backup) { '[ERROR] DNS backup failed - changes skipped' }
    else {
        try {
            Set-DnsClientServerAddress -InterfaceIndex $state.InterfaceIndex -ServerAddresses @('1.1.1.1','8.8.8.8') -ErrorAction Stop
            Clear-DnsClientCache -ErrorAction SilentlyContinue
            $now = (Get-DnsClientServerAddress -InterfaceIndex $state.InterfaceIndex -AddressFamily IPv4).ServerAddresses
            "DNS after: $($now -join ', ')"
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $null = Resolve-DnsName www.google.com -Type A -ErrorAction SilentlyContinue
            $sw.Stop()
            "Resolve www.google.com: $($sw.ElapsedMilliseconds) ms"
        }
        catch { "[ERROR] DNS failed: $($_.Exception.Message)" }
    }
}

foreach ($id in @('WuCache','UserTemp')) {
    $t = @(Get-WuoCleanupTarget | Where-Object { $_.Id -eq $id })[0]
    if (-not $t) { "TARGET $id not found"; continue }
    $before = Get-WuoFolderStat -Path $t.Path -MinAgeHours $t.MinAgeHours
    "$id before: $([math]::Round($before.Bytes/1MB,1)) MB"
    Clear-WuoTargetFile -Target $t
    $after = Get-WuoFolderStat -Path $t.Path -MinAgeHours $t.MinAgeHours
    "$id after: $([math]::Round($after.Bytes/1MB,1)) MB"
}

# ---------------------------------------------------------------- 3
Write-Step '3/6 Visual effects'
Set-VisualEffects -Mode 'Performance'
Disable-WindowsAnimations

# ---------------------------------------------------------------- 4
Write-Step '4/6 State verification'
"Evil file: $(Test-Path (Join-Path $evilDir 'RuntimeBroker.exe'))"
foreach ($n in $evilTasks) { "Task $n : $([bool](Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue))" }
"Connections to C2: $(@(Get-NetTCPConnection -RemoteAddress '196.251.122.57' -ErrorAction SilentlyContinue).Count)"
$dnsNow = @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.ServerAddresses })
foreach ($d in $dnsNow) { "DNS $($d.InterfaceAlias): $($d.ServerAddresses -join ', ')" }
$ve = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' -ErrorAction SilentlyContinue
"VisualFXSetting=$($ve.VisualFXSetting)"
$adv = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -ErrorAction SilentlyContinue
"TaskbarAnimations=$($adv.TaskbarAnimations)"

# ---------------------------------------------------------------- 5
Write-Step '5/6 Autotest'
try {
    $testOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'tests\run_tests.ps1') 2>&1 | Out-String
    $testOut -split "`n" | Where-Object { $_ -match 'ИТОГ:|PASS|FAIL' } | Select-Object -Last 4 | ForEach-Object { $_.Trim() }
}
catch { "AUTOTEST failed to start: $($_.Exception.Message)" }

Write-Step '6/6 Done'
Write-Host "Full report: $logFile" -ForegroundColor Green
Write-Host 'NEXT: run Microsoft Defender Offline Scan and change passwords from another device.' -ForegroundColor Yellow
Stop-Transcript | Out-Null
