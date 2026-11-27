#Requires -Version 5.1
<#
.SYNOPSIS
    Расширенный мастер: максимум функций в одну очередь
.DESCRIPTION
    Выполняет по очереди 12 этапов: удаление инфекции, полный бэкап состояния,
    DNS, очистку, визуальные эффекты, игровые настройки, схему питания,
    TRIM, конфиденциальность, аудит, проверку и автотест.
    НЕ отключает службы вручную и НЕ делает откат - это остаётся ручным.
    Запускается только через Full-Auto-Fix-All.bat.
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSCommandPath
$logDir = Join-Path $root 'logs'
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$logFile = Join-Path $logDir 'full_autofix_all_result.txt'

Start-Transcript -Path $logFile -Force | Out-Null

function Write-AllStep {
    param([string]$Text)
    Write-Host "`n========== $Text ==========" -ForegroundColor Cyan
}

$script:RootPath = $root
$script:Version = '1.5.0'
$script:CurrentProfile = 'SAFE'
$script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $script:IsAdmin) {
    Write-Host '[ERROR] Administrator rights required. Use Full-Auto-Fix-All.bat' -ForegroundColor Red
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
$script:Config.safety.confirmDangerousOperations = $false

foreach ($m in @('Logging.ps1','Restore.ps1','SystemInfo.ps1','Performance.ps1','Gaming.ps1','Services.ps1','Network.ps1','Privacy.ps1','Cleanup.ps1','PowerPlan.ps1','Storage.ps1','Startup.ps1','Benchmark.ps1','Update.ps1','Settings.ps1')) {
    . (Join-Path $root "modules\$m") 6>$null
}
Initialize-Logging 6>$null

# ---------------------------------------------------------------- 1
Write-AllStep '1/12 Remove infection'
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
Write-AllStep '2/12 Preflight backups (power, startup, services)'
$plans = @(Get-WuoPowerPlan)
$activePlan = $plans | Where-Object { $_.Active } | Select-Object -First 1
$procState = Get-WuoProcessorState
$powerBackup = New-Backup -Category 'power' -Description 'Full-Auto-Fix-All: power preflight' -Data @{
    ActiveGuid = if ($activePlan) { $activePlan.Guid } else { '' }
    Processor  = $procState
} 6>$null
"POWER backup: $([bool]$powerBackup)"

$startupItems = @(Get-WuoStartupProgram)
$startupBackup = New-Backup -Category 'startup' -Description 'Full-Auto-Fix-All: startup list preflight' -Data $startupItems 6>$null
"STARTUP backup: $([bool]$startupBackup) items=$($startupItems.Count)"

$servicesData = @()
foreach ($o in @($script:OptionalServices)) {
    try {
        $svc = Get-Service -Name $o.Name -ErrorAction Stop
        $delayed = $false
        try {
            $rk = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($o.Name)" -Name DelayedAutostart -ErrorAction Stop
            $delayed = ([int]$rk.DelayedAutostart -eq 1)
        }
        catch {}
        $servicesData += @{
            Name = $svc.Name; DisplayName = $svc.DisplayName
            Status = $svc.Status.ToString(); StartType = $svc.StartType.ToString()
            StartMode = $svc.StartType.ToString(); DelayedAutoStart = $delayed
        }
    }
    catch {}
}
$servicesBackup = New-Backup -Category 'services' -Description 'Full-Auto-Fix-All: services preflight' -Data $servicesData 6>$null
"SERVICES backup: $([bool]$servicesBackup) items=$($servicesData.Count)"

# ---------------------------------------------------------------- 3
Write-AllStep '3/12 DNS'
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
    $b = New-Backup -Category 'network' -Description 'DNS before Full-Auto-Fix-All' -Data $backupData 6>$null
    if (-not $b) { '[ERROR] DNS backup failed - changes skipped' }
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

# ---------------------------------------------------------------- 4
Write-AllStep '4/12 Cleanup (WU cache + Temp)'
foreach ($id in @('WuCache','UserTemp')) {
    $t = @(Get-WuoCleanupTarget | Where-Object { $_.Id -eq $id })[0]
    if (-not $t) { "TARGET $id not found"; continue }
    $before = Get-WuoFolderStat -Path $t.Path -MinAgeHours $t.MinAgeHours
    "$id before: $([math]::Round($before.Bytes/1MB,1)) MB"
    Clear-WuoTargetFile -Target $t
    $after = Get-WuoFolderStat -Path $t.Path -MinAgeHours $t.MinAgeHours
    "$id after: $([math]::Round($after.Bytes/1MB,1)) MB"
}

# ---------------------------------------------------------------- 5
Write-AllStep '5/12 Visual effects'
Set-VisualEffects -Mode 'Performance'
Disable-WindowsAnimations

# ---------------------------------------------------------------- 6
Write-AllStep '6/12 Game Mode and Game DVR'
Set-WuoGameMode -Enabled $true
Set-WuoGameDVR -Enabled $false

# ---------------------------------------------------------------- 7
Write-AllStep '7/12 Power plan (auto by device type)'
$hasBattery = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue).Count -gt 0
if ($hasBattery) {
    'Device: laptop/battery -> Balanced'
    Set-WuoPowerPlan -TemplateGuid '381b4222-f694-41f0-9685-ff5bb260df2e' -FriendlyName 'Сбалансированная'
}
else {
    'Device: desktop -> Ultimate Performance (fallback: High performance)'
    $ultimateGuid = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    $plans = @(Get-WuoPowerPlan)
    if ($plans | Where-Object { $_.Guid -eq $ultimateGuid }) {
        Set-WuoPowerPlan -TemplateGuid $ultimateGuid -FriendlyName 'Максимальная производительность'
    }
    else {
        Set-WuoPowerPlan -TemplateGuid '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' -FriendlyName 'Высокая производительность' -AllowDuplicate
    }
}
"Current plan: $((powercfg /getactivescheme) -join ' ')"

# ---------------------------------------------------------------- 8
Write-AllStep '8/12 TRIM (SSD only)'
$ssd = @(Get-PhysicalDisk -ErrorAction SilentlyContinue | Where-Object { $_.MediaType -eq 'SSD' })
if ($ssd.Count -eq 0) {
    'No SSD detected - TRIM check skipped'
}
else {
    $trim = Test-WuoTrim
    $disabled = $false
    if ($trim) { foreach ($k in $trim.Keys) { if ($trim[$k] -ne 0) { $disabled = $true } } }
    if ($disabled) { Set-WuoTrimEnable } else { 'TRIM already enabled' }
}

# ---------------------------------------------------------------- 9
Write-AllStep '9/12 Privacy recommended set (1-4)'
Set-WuoTelemetry | Out-Null
Set-WuoAdvertisingId | Out-Null
Set-WuoTailoredExperience | Out-Null
Set-WuoFeedbackRequest | Out-Null
'Privacy set applied (telemetry, ad ID, personalized offers, feedback)'

# ---------------------------------------------------------------- 10
Write-AllStep '10/12 Audit (startup, services, disks, network)'
"Startup entries: $(@(Get-WuoStartupProgram).Count)"
"Optional services: $(@($script:OptionalServices).Count)"
foreach ($o in @($script:OptionalServices)) { "  OPTIONAL: $($o.Name) AutoSafe=$($o.AutoSafe)" }
$tasksLogon = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
    foreach ($tr in @($_.Triggers)) {
        $c = ''
        try { $c = $tr.CimClass.CimClassName } catch {}
        if ($c -like '*LogonTrigger*' -or $c -like '*BootTrigger*') { $true; break }
    }
})
"Logon/Boot tasks: $($tasksLogon.Count)"
foreach ($v in @(Get-WuoVolumeMap)) {
    "VOLUME: $($v.DriveLetter): free=$($v.FreeGB)GB size=$($v.SizeGB)GB type=$($v.MediaType) disk=$($v.FriendlyName)"
}
foreach ($a in @(Get-WuoNetAdapter)) { "ADAPTER: $($a.Name) $($a.Status) $($a.LinkSpeed)" }

# ---------------------------------------------------------------- 11
Write-AllStep '11/12 Verification'
"Evil file: $(Test-Path (Join-Path $evilDir 'RuntimeBroker.exe'))"
foreach ($n in $evilTasks) { "Task $n : $([bool](Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue))" }
"Connections to C2: $(@(Get-NetTCPConnection -RemoteAddress '196.251.122.57' -ErrorAction SilentlyContinue).Count)"
$ve = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' -ErrorAction SilentlyContinue
"VisualFXSetting=$($ve.VisualFXSetting)"
$adv = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -ErrorAction SilentlyContinue
"TaskbarAnimations=$($adv.TaskbarAnimations)"
"Backups total: $(@(Get-ChildItem (Join-Path $root 'backups') -File -ErrorAction SilentlyContinue).Count)"

# ---------------------------------------------------------------- 12
Write-AllStep '12/12 Autotest and report'
try {
    $testOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'tests\run_tests.ps1') 2>&1 | Out-String
    $testOut -split "`n" | Where-Object { $_ -match 'ИТОГ:|PASS|FAIL' } | Select-Object -Last 4 | ForEach-Object { $_.Trim() }
}
catch { "AUTOTEST failed to start: $($_.Exception.Message)" }

Write-Host "`nDONE. Full report: $logFile" -ForegroundColor Green
Write-Host 'NOT done automatically: manual service shutdown, startup disabling, restore, benchmark, program update.' -ForegroundColor Yellow
Write-Host 'NEXT: Defender Offline Scan and change passwords from another device.' -ForegroundColor Yellow
Stop-Transcript | Out-Null
