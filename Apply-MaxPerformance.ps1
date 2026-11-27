#Requires -Version 5.1
<#
.SYNOPSIS
    Патч максимальной производительности через штатные настройки Windows
.DESCRIPTION
    Применяет безопасный, но агрессивный набор: схема питания, лимиты CPU,
    визуальные эффекты, фоновые приложения, Game Mode/Game DVR, TRIM,
    telemetry tasks и конфиденциальность. Всё с бэкапами.
    НЕ трогает драйверы GPU, разгон, MMCSS, службы безопасности и загрузчик.
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSCommandPath
$logDir = Join-Path $root 'logs'
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$logFile = Join-Path $logDir 'max_performance_result.txt'

Start-Transcript -Path $logFile -Force | Out-Null

function Write-MaxStep {
    param([string]$Text)
    Write-Host "`n== $Text ==" -ForegroundColor Cyan
}

$script:RootPath = $root
$script:Version = '1.5.0'
$script:CurrentProfile = 'GAMING'
$script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $script:IsAdmin) {
    Write-Host '[ERROR] Administrator rights required. Use Apply-MaxPerformance.bat' -ForegroundColor Red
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
    Write-Host '[ERROR] Dry Run is enabled - disable it in menu 18 -> 5' -ForegroundColor Red
    Stop-Transcript | Out-Null
    exit 1
}
$script:Config.safety.confirmDangerousOperations = $false

foreach ($m in @('Logging.ps1','Restore.ps1','Performance.ps1','Gaming.ps1','Services.ps1','Network.ps1','Privacy.ps1','Cleanup.ps1','PowerPlan.ps1','Storage.ps1','Startup.ps1')) {
    . (Join-Path $root "modules\$m") 6>$null
}
try { Initialize-Logging 6>$null } catch {}

Write-Host ''
Write-Host 'МАКСИМАЛЬНАЯ ПРОИЗВОДИТЕЛЬНОСТЬ' -ForegroundColor Green
Write-Host 'ВНИМАНИЕ: процессор будет работать на повышенных частотах.' -ForegroundColor Yellow
Write-Host 'Это увеличивает нагрев и энергопотребление. На ноутбуке лимит 100% НЕ ставится.' -ForegroundColor Yellow
Write-Host 'Все изменения имеют бэкапы: главное меню -> 16.' -ForegroundColor Yellow

$hasBattery = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue).Count -gt 0
$deviceType = if ($hasBattery) { 'LAPTOP' } else { 'DESKTOP' }
"DEVICE_TYPE=$deviceType"

# 1. Power plan
Write-MaxStep '1/9 Power plan'
if ($hasBattery) {
    'Laptop: Balanced plan (no 100% minimum on battery)'
    Set-WuoPowerPlan -TemplateGuid '381b4222-f694-41f0-9685-ff5bb260df2e' -FriendlyName 'Сбалансированная'
}
else {
    'Desktop: Ultimate Performance plan (fallback: High performance)'
    $ultimateGuid = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    $plans = @(Get-WuoPowerPlan)
    if ($plans | Where-Object { $_.Guid -eq $ultimateGuid }) {
        Set-WuoPowerPlan -TemplateGuid $ultimateGuid -FriendlyName 'Максимальная производительность'
    }
    else {
        Set-WuoPowerPlan -TemplateGuid '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' -FriendlyName 'Высокая производительность' -AllowDuplicate
    }
}
"ACTIVE_PLAN=$((powercfg /getactivescheme) -join ' ')"

# 2. CPU limits (desktop only)
Write-MaxStep '2/9 CPU limits'
if ($hasBattery) {
    'Skipped on laptop (battery heat protection)'
}
else {
    Set-WuoProcessorState -Minimum 100 -Maximum 100
    $st = Get-WuoProcessorState
    "CPU AC: min=$($st.AcMin) max=$($st.AcMax) | DC: min=$($st.DcMin) max=$($st.DcMax)"
}

# 3. Visual effects
Write-MaxStep '3/9 Visual effects'
Set-VisualEffects -Mode 'Performance'
Disable-WindowsAnimations
Optimize-Explorer

# 4. Background apps
Write-MaxStep '4/9 Background apps'
Disable-BackgroundApps

# 5. Game settings
Write-MaxStep '5/9 Game Mode / Game DVR'
Set-WuoGameMode -Enabled $true
Set-WuoGameDVR -Enabled $false

# 6. TRIM on SSD
Write-MaxStep '6/9 TRIM (SSD only)'
$ssd = @(Get-PhysicalDisk -ErrorAction SilentlyContinue | Where-Object { $_.MediaType -eq 'SSD' })
if ($ssd.Count -eq 0) { 'No SSD detected - skipped' }
else {
    $trim = Test-WuoTrim
    $disabled = $false
    if ($trim) { foreach ($key in $trim.Keys) { if ($trim[$key] -ne 0) { $disabled = $true } } }
    if ($disabled) { Set-WuoTrimEnable } else { 'TRIM already enabled' }
}

# 7. Telemetry tasks
Write-MaxStep '7/9 Telemetry scheduler tasks'
Optimize-TaskScheduler

# 8. Privacy
Write-MaxStep '8/9 Privacy recommended set'
Set-WuoTelemetry | Out-Null
Set-WuoAdvertisingId | Out-Null
Set-WuoTailoredExperience | Out-Null
Set-WuoFeedbackRequest | Out-Null
'Privacy set applied'

# 9. Verification
Write-MaxStep '9/9 Verification'
$ve = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' -ErrorAction SilentlyContinue
$adv = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -ErrorAction SilentlyContinue
"VisualFXSetting=$($ve.VisualFXSetting) TaskbarAnimations=$($adv.TaskbarAnimations)"
"ACTIVE_PLAN=$((powercfg /getactivescheme) -join ' ')"
"BACKUPS=$(@(Get-ChildItem (Join-Path $root 'backups') -File -ErrorAction SilentlyContinue).Count)"

Write-Host "`nDONE. Report: $logFile" -ForegroundColor Green
Write-Host 'NOT touched: GPU drivers/overclock, MMCSS, security services, bootloader, pagefile, TRIM disable.' -ForegroundColor Yellow
Stop-Transcript | Out-Null
