#Requires -Version 5.1
<#
.SYNOPSIS
    Интеграционные тесты бэкапа и отката (только HKCU, без прав администратора)
.DESCRIPTION
    Проверяет полный цикл: бэкап -> изменение -> откат -> сверка.
    Использует уникальные тестовые ключи и временную папку бэкапов.
    Все созданные ключи и файлы удаляются в finally.
.NOTES
    Правило выкатки: docs/RELEASE_RULE.md
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
$pass = 0
$fail = 0

function Assert-WuoRestoreTest {
    param([string]$Name, [bool]$Ok, [string]$Details = '')
    if ($Ok) {
        $script:pass++
        Write-Host ("PASS  {0,-46} {1}" -f $Name, $Details) -ForegroundColor Green
    }
    else {
        $script:fail++
        Write-Host ("FAIL  {0,-46} {1}" -f $Name, $Details) -ForegroundColor Red
    }
}

$script:RootPath = $root
$script:Version = '1.5.0'
$script:CurrentProfile = 'SAFE'
$script:IsAdmin = $false
try {
    $script:Config = Get-Content (Join-Path $root 'config\settings.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
}
catch {
    Write-Host "[ERROR] Cannot read config: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

foreach ($m in @('Logging.ps1', 'Restore.ps1')) {
    . (Join-Path $root "modules\$m") 6>$null
}
try { Initialize-Logging 6>$null } catch {}

$suffix = [guid]::NewGuid().ToString('N').Substring(0, 12)
$testKey = "HKCU:\Software\WuoRestoreProbe_$suffix"
$ghostKey = "HKCU:\Software\WuoRestoreGhost_$suffix"
$tempBackups = Join-Path $env:TEMP "WuoRestoreProbe_$suffix"
$oldBackups = $script:BackupsPath
$oldLogPath = $script:LogPath

try {
    New-Item -ItemType Directory -Path $tempBackups -Force | Out-Null
    $script:BackupsPath = $tempBackups
    $script:LogPath = Join-Path $tempBackups 'test_restore.log'

    # --- 1. Подготовка ключа со всеми типами значений ---
    New-Item -Path $testKey -Force | Out-Null
    Set-ItemProperty -Path $testKey -Name 'DwordValue' -Value 42 -Type DWord
    Set-ItemProperty -Path $testKey -Name 'StringValue' -Value 'orig-string' -Type String
    Set-ItemProperty -Path $testKey -Name 'ExpandValue' -Value '%SystemRoot%\orig' -Type ExpandString
    Set-ItemProperty -Path $testKey -Name 'BinaryValue' -Value ([byte[]](1,2,3,4)) -Type Binary
    Set-ItemProperty -Path $testKey -Name 'MultiValue' -Value ([string[]]@('a','b')) -Type MultiString
    Set-WuoRegistryValueRaw -Path $testKey -Name '' -Value 'default-orig' -Kind ([Microsoft.Win32.RegistryValueKind]::String)

    # --- 2. Бэкап ---
    $backupPath = Backup-RegistryKey -Path $testKey -Description 'Integration probe'
    Assert-WuoRestoreTest 'Бэкап создан' ([bool]$backupPath -and (Test-Path $backupPath)) "path=$backupPath"
    if (-not $backupPath) { throw 'Backup failed' }

    $backup = Read-WuoBackup -Path $backupPath
    Assert-WuoRestoreTest 'Existed=true в бэкапе' ($backup.Data.Existed -eq $true) "existed=$($backup.Data.Existed)"
    $expectedNames = @('(default)','DwordValue','StringValue','ExpandValue','BinaryValue','MultiValue')
    $actualNames = @($backup.Data.Values.PSObject.Properties | ForEach-Object { $_.Name })
    $allPresent = ($expectedNames | Where-Object { $actualNames -notcontains $_ }).Count -eq 0
    Assert-WuoRestoreTest 'Все значения попали в бэкап' $allPresent "names=$($actualNames -join ',')"

    # --- 3. Изменение: меняем значения, добавляем новое, удаляем одно ---
    Set-ItemProperty -Path $testKey -Name 'DwordValue' -Value 999 -Type DWord
    Set-ItemProperty -Path $testKey -Name 'StringValue' -Value 'CHANGED' -Type String
    Set-WuoRegistryValueRaw -Path $testKey -Name '' -Value 'CHANGED-DEFAULT' -Kind ([Microsoft.Win32.RegistryValueKind]::String)
    Set-ItemProperty -Path $testKey -Name 'CreatedByProgram' -Value 1 -Type DWord
    Remove-ItemProperty -Path $testKey -Name 'MultiValue' -Force

    # --- 4. Откат ---
    Restore-RegistryFromBackup -Data $backup.Data

    $item = Get-Item -Path $testKey -ErrorAction SilentlyContinue
    Assert-WuoRestoreTest 'Ключ существует после отката' ($null -ne $item) ''

    if ($item) {
        Assert-WuoRestoreTest 'DWord восстановлен' ($item.GetValue('DwordValue') -eq 42) "value=$($item.GetValue('DwordValue'))"
        Assert-WuoRestoreTest 'String восстановлен' ($item.GetValue('StringValue') -eq 'orig-string') "value=$($item.GetValue('StringValue'))"
        $expandRaw = $item.GetValue('ExpandValue', $null, 'DoNotExpandEnvironmentNames')
        $expandKind = $item.GetValueKind('ExpandValue').ToString()
        Assert-WuoRestoreTest 'ExpandString восстановлен' (($expandRaw -eq '%SystemRoot%\orig') -and ($expandKind -eq 'ExpandString')) "raw=$expandRaw kind=$expandKind"
        $binary = @($item.GetValue('BinaryValue'))
        $binaryOk = ($binary.Count -eq 4) -and ($binary[0] -eq 1) -and ($binary[1] -eq 2) -and ($binary[2] -eq 3) -and ($binary[3] -eq 4)
        Assert-WuoRestoreTest 'Binary восстановлен' $binaryOk "bytes=$($binary -join ',')"
        $multi = @($item.GetValue('MultiValue'))
        Assert-WuoRestoreTest 'MultiString восстановлен' (($multi.Count -eq 2) -and ($multi[0] -eq 'a') -and ($multi[1] -eq 'b')) "values=$($multi -join ',')"
        Assert-WuoRestoreTest 'Значение по умолчанию восстановлено' ($item.GetValue('') -eq 'default-orig') "value=$($item.GetValue(''))"
        Assert-WuoRestoreTest 'Созданное значение удалено' ($null -eq $item.GetValue('CreatedByProgram')) ''
    }

    # --- 5. Ветка, которой не было до бэкапа, удаляется при откате ---
    $ghostBackup = Backup-RegistryKey -Path $ghostKey -Description 'Ghost branch probe'
    Assert-WuoRestoreTest 'Бэкап несуществующей ветки создан' ([bool]$ghostBackup) ''
    if ($ghostBackup) {
        $ghostData = Read-WuoBackup -Path $ghostBackup
        Assert-WuoRestoreTest 'Existed=false в бэкапе' ($ghostData.Data.Existed -eq $false) "existed=$($ghostData.Data.Existed)"
        New-Item -Path $ghostKey -Force | Out-Null
        Set-ItemProperty -Path $ghostKey -Name 'Temp' -Value 1 -Type DWord
        Restore-RegistryFromBackup -Data $ghostData.Data
        Assert-WuoRestoreTest 'Созданная ветка удалена при откате' (-not (Test-Path $ghostKey)) ''
    }

    # --- 6. ZIP-бэкап читается тем же путьм ---
    $oldCompress = $script:Config.backup.compressBackups
    try {
        $script:Config.backup.compressBackups = $true
        $zipBackup = New-Backup -Category 'system' -Description 'ZIP probe' -Data @{ Marker = 'zip-ok' } 6>$null
        Assert-WuoRestoreTest 'ZIP-бэкап создан' ($zipBackup -like '*.zip') "path=$zipBackup"
        if ($zipBackup) {
            $zipData = Read-WuoBackup -Path $zipBackup
            Assert-WuoRestoreTest 'ZIP-бэкап прочитан' ($zipData.Data.Marker -eq 'zip-ok') ''
        }
    }
    finally { $script:Config.backup.compressBackups = $oldCompress }

    # --- 7. Один бэкап в списке — массив, не Hashtable ---
    $tmpDir = Join-Path $tempBackups 'single'
    New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
    $oldPath = $script:BackupsPath
    try {
        $script:BackupsPath = $tmpDir
        $null = New-Backup -Category 'system' -Description 'Single probe' -Data @{ Marker = 1 } 6>$null
        $list = @(Get-BackupList -Category 'system')
        $singleOk = ($list.Count -eq 1) -and ($list[0] -is [hashtable]) -and ($list[0].FilePath)
        Assert-WuoRestoreTest 'Один бэкап — массив' $singleOk "count=$($list.Count) itemType=$($list[0].GetType().Name)"
    }
    finally { $script:BackupsPath = $oldPath }
}
catch {
    $script:fail++
    Write-Host ("FAIL  ИСКЛЮЧЕНИЕ: {0}" -f $_.Exception.Message) -ForegroundColor Red
}
finally {
    if (Test-Path $testKey) { Remove-Item -Path $testKey -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-Path $ghostKey) { Remove-Item -Path $ghostKey -Recurse -Force -ErrorAction SilentlyContinue }
    if ((Test-Path $testKey) -or (Test-Path $ghostKey)) { $script:fail++; Write-Host 'FAIL  Тестовые ключи не удалены' -ForegroundColor Red }
    $script:BackupsPath = $oldBackups
    $script:LogPath = $oldLogPath
    if (Test-Path $tempBackups) { Remove-Item -Path $tempBackups -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-Path $tempBackups) { $script:fail++; Write-Host 'FAIL  Временная папка не удалена' -ForegroundColor Red }
}

Write-Host ''
Write-Host ("INTEGRATION RESTORE: PASS={0} FAIL={1}" -f $pass, $fail) -ForegroundColor $(if ($fail -eq 0) { 'Green' } else { 'Red' })
if ($fail -gt 0) { exit 1 }
exit 0
