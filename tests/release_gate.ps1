#Requires -Version 5.1
<#
.SYNOPSIS
    Обязательные ворота перед выкаткой на GitHub
.DESCRIPTION
    Проверяет синтаксис, BOM, дубли функций, версии, конфиг, бэкапы
    и запускает автотест 3 раза (2 параллельно + 1 последовательно
    в отдельном процессе с -NoPause).
    Возвращает 0 только если все автоматические проверки пройдены.
.NOTES
    Правило: docs/RELEASE_RULE.md
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
$pass = 0
$fail = 0
$gateStart = Get-Date

function Assert-ReleaseGate {
    param([string]$Name, [bool]$Ok, [string]$Details = '')
    if ($Ok) {
        $script:pass++
        Write-Host ("PASS  {0,-44} {1}" -f $Name, $Details) -ForegroundColor Green
    }
    else {
        $script:fail++
        Write-Host ("FAIL  {0,-44} {1}" -f $Name, $Details) -ForegroundColor Red
    }
}

Write-Host '============================================================' -ForegroundColor Cyan
Write-Host ' RELEASE GATE - Windows Ultimate Optimizer' -ForegroundColor Cyan
Write-Host '============================================================' -ForegroundColor Cyan

$allPs1 = @(Get-ChildItem $root -Filter '*.ps1' -Recurse)

# 1. BOM
$noBom = @()
foreach ($f in $allPs1) {
    $b = [System.IO.File]::ReadAllBytes($f.FullName)
    if (-not ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)) { $noBom += $f.Name }
}
Assert-ReleaseGate 'UTF-8 BOM у всех ps1' ($noBom.Count -eq 0) "files=$($allPs1.Count) bad=$($noBom.Count)"

# 2. Syntax
$badSyntax = @()
foreach ($f in $allPs1) {
    $errs = $null; $toks = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$toks, [ref]$errs)
    if ($errs.Count -gt 0) { $badSyntax += $f.Name }
}
Assert-ReleaseGate 'Синтаксис всех ps1' ($badSyntax.Count -eq 0) "bad=$($badSyntax.Count)"

# 3. Duplicate functions
$defs = @{}; $dups = @()
foreach ($f in $allPs1) {
    $errs = $null; $toks = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$toks, [ref]$errs)
    foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        if ($defs.ContainsKey($fn.Name)) { $dups += "$($fn.Name): $($defs[$fn.Name]) / $($f.Name)" }
        else { $defs[$fn.Name] = $f.Name }
    }
}
Assert-ReleaseGate 'Нет дублей функций' ($dups.Count -eq 0) "defs=$($defs.Count) dups=$($dups.Count)"

# 4. Version consistency
try {
    $cfg = Get-Content (Join-Path $root 'config\settings.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $expected = [string]$cfg.version
    # Используем отдельный скрипт как единственный источник проверки версий
    $verOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'tests\check_file_versions.ps1') 2>&1 | Out-String
    $verOk = ($LASTEXITCODE -eq 0) -and ($verOut -match 'Все версии совпадают')
    Assert-ReleaseGate 'Версии совпадают' $verOk "expected=$expected"
}
catch {
    Assert-ReleaseGate 'Версии совпадают' $false $_.Exception.Message
}

# 5. Config sections
$need = @('version','language','backup','logging','safety','profiles','modules','updateServer')
$missing = @($need | Where-Object { $cfg.PSObject.Properties.Name -notcontains $_ })
Assert-ReleaseGate 'Секции конфига' ($missing.Count -eq 0) "missing=$($missing.Count)"

# 6. Backups readable
$script:RootPath = $root
$script:Version = $expected
$script:Config = $cfg
$script:IsAdmin = $false
foreach ($m in @('Logging.ps1','Restore.ps1')) {
    . (Join-Path $root "modules\$m") 6>$null
}
try {
    $backups = @(Get-BackupList)
    $filesOnDisk = @(Get-ChildItem (Join-Path $root 'backups') -File -ErrorAction SilentlyContinue |
                     Where-Object { $_.Extension -in @('.json', '.zip') -and $_.Name -notlike '*.tmp.zip' })
    $ok = ($backups.Count -gt 0) -and ($backups.Count -eq $filesOnDisk.Count)
    Assert-ReleaseGate 'Бэкапы читаются' $ok "parsed=$($backups.Count) files=$($filesOnDisk.Count)"
}
catch {
    Assert-ReleaseGate 'Бэкапы читаются' $false $_.Exception.Message
}

# 7. Интеграционные тесты отката
$restoreOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'tests\test_restore.ps1') 2>&1 | Out-String
$restoreOk = ($LASTEXITCODE -eq 0) -and ($restoreOut -match 'INTEGRATION RESTORE:\s*PASS=\d+\s+FAIL=0')
Assert-ReleaseGate 'Интеграционные тесты отката' $restoreOk 'backup -> change -> restore'

# 8. Autotest x3 (2 parallel + 1 foreground)
$testFile = Join-Path $root 'tests\run_tests.ps1'
$jobs = @()
$jobs += Start-Job -ScriptBlock { param($f) $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $f -NoPause 2>&1 | Out-String; [pscustomobject]@{ Out = $o; Code = $LASTEXITCODE } } -ArgumentList $testFile
$jobs += Start-Job -ScriptBlock { param($f) $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $f -NoPause 2>&1 | Out-String; [pscustomobject]@{ Out = $o; Code = $LASTEXITCODE } } -ArgumentList $testFile
$null = Wait-Job $jobs -Timeout 300
$parallelOk = 0
foreach ($j in $jobs) {
    $result = Receive-Job $j -ErrorAction SilentlyContinue
    $out = if ($result) { [string]$result.Out } else { '' }
    $code = if ($result) { [int]$result.Code } else { -1 }
    # Кириллица в дочерних заданиях может прийти в другой кодировке:
    # проверяем ASCII-часть, требуем WARN 0, FAIL 0 и нулевой код возврата
    if ($j.State -eq 'Completed' -and $code -eq 0 -and $out -match 'PASS\s+\d+\s+\|\s+WARN\s+0\s+\|\s+FAIL\s+0') { $parallelOk++ }
    Remove-Job $j -Force -ErrorAction SilentlyContinue
}
Assert-ReleaseGate 'Автотест: 2 параллельных' ($parallelOk -eq 2) "ok=$parallelOk/2"

$foreground = & powershell -NoProfile -ExecutionPolicy Bypass -File $testFile -NoPause 2>&1 | Out-String
$foregroundCode = $LASTEXITCODE
Assert-ReleaseGate 'Автотест: последовательный' (($foregroundCode -eq 0) -and ($foreground -match 'PASS\s+\d+\s+\|\s+WARN\s+0\s+\|\s+FAIL\s+0')) 'done'

# Убираем отчёты, созданные этим прогоном ворот
$newReports = @(Get-ChildItem (Join-Path $root 'reports') -Filter 'autotest_*.json' -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -gt $gateStart })
foreach ($r in $newReports) { Remove-Item -LiteralPath $r.FullName -Force -ErrorAction SilentlyContinue }

Write-Host ''
Write-Host ("RELEASE GATE: PASS={0} FAIL={1} reportsCleaned={2}" -f $pass, $fail, $newReports.Count) -ForegroundColor $(if ($fail -eq 0) { 'Green' } else { 'Red' })
if ($fail -gt 0) {
    Write-Host 'ВЫКАТКА ЗАПРЕЩЕНА. Сначала исправьте ошибки.' -ForegroundColor Red
    exit 1
}
Write-Host 'АВТОМАТИЧЕСКИЕ ПРОВЕРКИ ПРОЙДЕНЫ. Требуется подтвердить стадию 1 (построчный аудит агентами), чек-лист и явное разрешение пользователя перед выкаткой.' -ForegroundColor Green
exit 0
