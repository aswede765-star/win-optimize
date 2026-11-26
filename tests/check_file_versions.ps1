#Requires -Version 5.1
<#
.SYNOPSIS
    Проверка согласованности версий в скриптах и конфиге
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File "tests\check_file_versions.ps1"
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
$cfgPath = Join-Path $root 'config\settings.json'

try {
    $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
}
catch {
    Write-Host "[ERROR] Cannot read config: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

$expected = [string]$cfg.version
Write-Host "Expected version: $expected" -ForegroundColor Cyan

$bad = @()
$files = @(Get-ChildItem $root -Filter *.ps1 -Recurse)
foreach ($f in $files) {
    $text = Get-Content $f.FullName -Raw -Encoding UTF8
    $matches = [regex]::Matches($text, '\$script:Version\s*=\s*["'']([0-9]+\.[0-9]+\.[0-9]+)["'']')
    foreach ($m in $matches) {
        $found = $m.Groups[1].Value
        if ($found -ne $expected) {
            $bad += "$($f.FullName): $found"
            Write-Host ("MISMATCH {0}: {1}" -f $f.Name, $found) -ForegroundColor Red
        }
    }
}

if ($bad.Count -eq 0) {
    Write-Host "[OK] All versions match: $expected" -ForegroundColor Green
    exit 0
}
Write-Host ("[FAIL] Mismatches: {0}" -f $bad.Count) -ForegroundColor Red
exit 1
