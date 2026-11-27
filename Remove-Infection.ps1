$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root = Split-Path -Parent $PSCommandPath
$log = Join-Path $root 'logs\infection_cleanup_result.txt'
Start-Transcript -Path $log -Force | Out-Null

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
"ADMIN=$isAdmin"

if (-not $isAdmin) {
    Write-Host '[ERROR] Administrator rights required' -ForegroundColor Red
    Stop-Transcript | Out-Null
    exit 1
}

$tasks = @('ScheduledDef','ProgramDataUpdate','SvcRestartTaskWindowsLogins')
foreach ($name in $tasks) {
    $t = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if (-not $t) { "TASK $name : not found"; continue }
    try {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction Stop
        "TASK $name : removed"
    }
    catch { "TASK $name : FAILED $($_.Exception.Message)" }
}

$evilPath = 'C:\ProgramData\Windows\Microsoft\RuntimeBroker.exe'
$procs = @(Get-CimInstance Win32_Process -Filter "Name = 'RuntimeBroker.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ExecutablePath -like 'C:\ProgramData\Windows\Microsoft\*' })
foreach ($p in $procs) {
    try {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop
        "PROCESS $($p.ProcessId) stopped"
    }
    catch { "PROCESS $($p.ProcessId) : FAILED $($_.Exception.Message)" }
}

if (Test-Path 'C:\ProgramData\Windows\Microsoft') {
    $p = Get-Item -LiteralPath 'C:\ProgramData\Windows\Microsoft' -Force
    if (($p.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        Write-Host '[ERROR] Path is a reparse point - refusing recursive delete' -ForegroundColor Red
    }
    else {
        try {
            Remove-Item 'C:\ProgramData\Windows\Microsoft' -Recurse -Force -ErrorAction Stop
            'FILE TREE removed'
        }
        catch { "FILE TREE : FAILED $($_.Exception.Message)" }
    }
}
else { 'FILE TREE : already absent' }

""
"Verification:"
"  File exists: $(Test-Path $evilPath)"
"  Tasks left: $(@($tasks | Where-Object { Get-ScheduledTask -TaskName $_ -ErrorAction SilentlyContinue }).Count)"
"  C2 connections left: $(@(Get-NetTCPConnection -RemoteAddress '196.251.122.57' -ErrorAction SilentlyContinue).Count)"

Write-Host ''
Write-Host 'NEXT: run a full Microsoft Defender Offline Scan and change all passwords from another device.' -ForegroundColor Yellow
Stop-Transcript | Out-Null
