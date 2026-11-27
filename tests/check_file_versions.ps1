#Requires -Version 5.1
<#
.SYNOPSIS
    Проверка согласованности версий
.DESCRIPTION
    Источник версии - config\settings.json. Проверяются корневые *.ps1,
    modules\*.ps1, tests\*.ps1, README.md, CHANGELOG.md и UPDATES.txt.
    Старые копии в backups\, logs\ и reports\ не учитываются.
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
    Write-Host "[ОШИБКА] Не удалось прочитать конфиг: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

$expected = [string]$cfg.version
Write-Host "Ожидаемая версия: $expected" -ForegroundColor Cyan

$patterns = @(
    '(?i)\$script:Version\s*=\s*["'']([0-9]+\.[0-9]+\.[0-9]+)["'']',
    '(?i)(?<!script:)\bversion\s*=\s*["'']([0-9]+\.[0-9]+\.[0-9]+)["'']',
    '(?i)Версия:\s*([0-9]+\.[0-9]+\.[0-9]+)',
    "(?i)ЛАУНЧЕР\s+v([0-9]+\.[0-9]+\.[0-9]+)"
)

$bad = @()
$dirs = @($root, (Join-Path $root 'modules'), (Join-Path $root 'tests'))
$files = @()
foreach ($d in $dirs) {
    if (Test-Path -LiteralPath $d) {
        $files += @(Get-ChildItem -LiteralPath $d -File -Filter '*.ps1' -ErrorAction SilentlyContinue)
    }
}

foreach ($f in $files) {
    $text = Get-Content $f.FullName -Raw -Encoding UTF8
    foreach ($pattern in $patterns) {
        foreach ($m in [regex]::Matches($text, $pattern)) {
            $found = $m.Groups[1].Value
            if ($found -ne $expected) {
                $bad += "$($f.Name): $found"
                Write-Host ("НЕСООТВЕТСТВИЕ {0}: {1}" -f $f.Name, $found) -ForegroundColor Red
            }
        }
    }
}

# Документы
$readme = Join-Path $root 'README.md'
if (Test-Path -LiteralPath $readme) {
    $rt = Get-Content $readme -Raw -Encoding UTF8
    foreach ($m in [regex]::Matches($rt, 'Версия\s+([0-9]+\.[0-9]+\.[0-9]+)')) {
        if ($m.Groups[1].Value -ne $expected) {
            $bad += "README.md: $($m.Groups[1].Value)"
            Write-Host ("НЕСООТВЕТСТВИЕ README.md: {0}" -f $m.Groups[1].Value) -ForegroundColor Red
        }
    }
}

$changelog = Join-Path $root 'CHANGELOG.md'
if (Test-Path -LiteralPath $changelog) {
    $ct = Get-Content $changelog -Raw -Encoding UTF8
    $firstSection = [regex]::Match($ct, '(?m)^##\s+([0-9]+\.[0-9]+\.[0-9]+)')
    if ($firstSection.Success -and $firstSection.Groups[1].Value -ne $expected) {
        $bad += "CHANGELOG.md: $($firstSection.Groups[1].Value)"
        Write-Host ("НЕСООТВЕТСТВИЕ CHANGELOG.md: {0}" -f $firstSection.Groups[1].Value) -ForegroundColor Red
    }
}

$updates = Join-Path $root 'UPDATES.txt'
if (Test-Path -LiteralPath $updates) {
    $ut = Get-Content $updates -Raw -Encoding UTF8
    $top = [regex]::Match($ut, '(?m)^\d{2}\.\d{2}\.\d{4}\s*\|\s*([0-9]+\.[0-9]+\.[0-9]+)\s*\|')
    if ($top.Success -and $top.Groups[1].Value -ne $expected) {
        $bad += "UPDATES.txt: $($top.Groups[1].Value)"
        Write-Host ("НЕСООТВЕТСТВИЕ UPDATES.txt: {0}" -f $top.Groups[1].Value) -ForegroundColor Red
    }
}

$bad = @($bad | Select-Object -Unique)
if ($bad.Count -eq 0) {
    Write-Host "[OK] Все версии совпадают: $expected" -ForegroundColor Green
    exit 0
}
Write-Host ("[ОШИБКА] Несоответствий: {0}" -f $bad.Count) -ForegroundColor Red
exit 1
