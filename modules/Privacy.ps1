<#
.SYNOPSIS
    Модуль настроек конфиденциальности
.DESCRIPTION
    Телеметрия (с учётом редакции ОС), рекламный ID, персонализация, отзывы, геолокация.
    Каждое значение бэкапится; для ранее отсутствовавших значений фиксируется список удаления
#>

function Set-WuoRegistryValue {
    <#
    .SYNOPSIS
        Общая безопасная запись значения реестра.
        Если значения раньше не было - помечаем его в RemoveValues для корректного отката
    #>

    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)][string]$Name,
        [Parameter(Mandatory=$true)]$Value,
        [Parameter(Mandatory=$true)][ValidateSet("DWord", "String", "ExpandString", "Binary", "MultiString", "QWord")][string]$Type,
        [Parameter(Mandatory=$true)][string]$Description,
        [string]$Module = "Privacy"
    )

    $isMachine = $Path -like "HKLM:*"
    if ($isMachine -and -not (Test-AdminRequired)) { return $false }
    if (Test-WuoDryRun) { return $false }

    $existed = $false
    $originalDisplay = "отсутствовало"
    $pathExisted = Test-Path -LiteralPath $Path

    try {
        if (Test-Path $Path) {
            $props = Get-ItemProperty -Path $Path -ErrorAction Stop
            if ($props.PSObject.Properties.Name -contains $Name) {
                $existed = $true
                $originalDisplay = [string]$props.$Name
            }
        }
    }
    catch {}

    if ($existed -and $originalDisplay -eq [string]$Value) {
        Write-Host "[SKIP] $Name уже = $Value" -ForegroundColor Gray
        return $true
    }

    # Бэкап: либо вся ветка, либо отметка о созданных значениях
    $backupData = @{ Path = $Path; Existed = $pathExisted; Values = @{}; RemoveValues = @() }

    if (Test-Path $Path) {
        try {
            $item = Get-Item -Path $Path -ErrorAction Stop
            foreach ($vn in $item.GetValueNames()) {
                $key = if ([string]::IsNullOrEmpty($vn)) { "(default)" } else { $vn }
                $raw = $item.GetValue($vn, $null, 'DoNotExpandEnvironmentNames')
                $kind = $item.GetValueKind($vn)
                $stored = if ($kind -eq 'Binary') { @($raw | ForEach-Object { [int]$_ }) }
                          elseif ($kind -eq 'MultiString') { @($raw) }
                          else { $raw }
                $backupData.Values[$key] = @{ Value = $stored; Type = $kind.ToString() }
            }
        }
        catch {}
    }

    if (-not $existed) { $backupData.RemoveValues = @($Name) }

    $backup = New-Backup -Category "registry" -Description "$Description - $Path\$Name" -Data $backupData
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - изменение отменено" -ForegroundColor Red
        return $false
    }

    try {
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force -ErrorAction Stop | Out-Null }
        Set-ItemProperty -Path $Path -Name $Name -Value $Value -Type $Type -ErrorAction Stop

        Write-Log -Level "SUCCESS" -Module $Module -Operation "SetRegistryValue" -Status "SUCCESS" -Message "$Path\$Name" -OriginalValue $originalDisplay -NewValue ([string]$Value)
        return $true
    }
    catch {
        Write-Log -Level "ERROR" -Module $Module -Operation "SetRegistryValue" -Status "FAILED" -Message "$Path\$Name : $($_.Exception.Message)"
        Write-Host "[ОШИБКА] $Name : $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Remove-WuoRegistryValue {
    <#
    .SYNOPSIS
        Удаление значения с бэкапом (возврат к поведению по умолчанию)
    #>

    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)][string]$Name,
        [Parameter(Mandatory=$true)][string]$Description,
        [string]$Module = "Privacy"
    )

    if ($Path -like "HKLM:*" -and -not (Test-AdminRequired)) { return $false }
    if (Test-WuoDryRun) { return $false }

    if (-not (Test-Path $Path)) {
        Write-Host "[SKIP] Ветка отсутствует: $Path" -ForegroundColor Gray
        return $true
    }

    try {
        $props = Get-ItemProperty -Path $Path -ErrorAction Stop
        if ($props.PSObject.Properties.Name -notcontains $Name) {
            Write-Host "[SKIP] Значение уже отсутствует: $Name" -ForegroundColor Gray
            return $true
        }
    }
    catch {}

    $backup = Backup-RegistryKey -Path $Path -Description "$Description (перед удалением $Name)"
    if (-not $backup) {
        Write-Host "[ОШИБКА] Бэкап не создан - удаление отменено" -ForegroundColor Red
        return $false
    }

    try {
        Remove-ItemProperty -Path $Path -Name $Name -Force -ErrorAction Stop
        Write-Log -Level "SUCCESS" -Module $Module -Operation "RemoveRegistryValue" -Status "SUCCESS" -Message "$Path\$Name"
        return $true
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось удалить $Name : $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Get-WuoWindowsEdition {
    <#
    .SYNOPSIS
        Редакция ОС. Нужна для корректной настройки уровня телеметрии
    #>

    try {
        $reg = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction Stop
        if ($reg.EditionID) { return [string]$reg.EditionID }
    }
    catch {}

    try { return (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).Caption } catch {}
    return "Unknown"
}

function Get-WuoPrivacyState {
    $state = @{
        Telemetry      = "не задано (управляется ОС)"
        AdvertisingId  = "не задано (включён по умолчанию)"
        Tailored       = "не задано"
        Feedback       = "не задано"
        Location       = "не задано"
        Edition        = Get-WuoWindowsEdition
    }

    try {
        $v = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" -ErrorAction Stop).AllowTelemetry
        if ($null -ne $v) {
            $state.Telemetry = switch ([int]$v) {
                0 { "0 (Security - только Enterprise/Education/Server)" }
                1 { "1 (Required / базовая)" }
                2 { "2 (Enhanced)" }
                3 { "3 (Full / необязательная)" }
                default { "$v" }
            }
        }
    }
    catch {}

    try {
        $v = (Get-ItemProperty "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo" -ErrorAction Stop).Enabled
        if ($null -ne $v) { $state.AdvertisingId = if ($v -eq 0) { "отключён" } else { "включён" } }
    }
    catch {}

    try {
        $v = (Get-ItemProperty "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy" -ErrorAction Stop).TailoredExperiencesWithDiagnosticDataEnabled
        if ($null -ne $v) { $state.Tailored = if ($v -eq 0) { "отключено" } else { "включено" } }
    }
    catch {}

    try {
        $v = (Get-ItemProperty "HKCU:\SOFTWARE\Microsoft\Siuf\Rules" -ErrorAction Stop).NumberOfSIUFInPeriod
        if ($null -ne $v) { $state.Feedback = if ($v -eq 0) { "запросы отключены" } else { "запросы включены" } }
    }
    catch {}

    try {
        $v = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location" -ErrorAction Stop).Value
        if ($null -ne $v) { $state.Location = [string]$v }
    }
    catch {}

    return $state
}

function Set-WuoTelemetry {
    <#
    .SYNOPSIS
        Минимально доступный уровень телеметрии для конкретной редакции
    #>

    Write-Host "`n[INFO] Настройка уровня телеметрии..." -ForegroundColor Cyan

    $edition = Get-WuoWindowsEdition
    $supportsZero = $edition -match "Enterprise|Education|Server|IoTEnterprise"

    $level = 1
    if ($supportsZero) {
        Write-Host "  Редакция: $edition - доступен уровень 0 (Security)" -ForegroundColor Green
        $level = 0
    }
    else {
        Write-Host "  Редакция: $edition" -ForegroundColor White
        Write-Host "  [ВАЖНО] На Home/Pro уровень 0 не применяется: система приводит его к 1 (Required)" -ForegroundColor Yellow
        Write-Host "          Поэтому выставляется 1 - реальный минимум для этой редакции" -ForegroundColor Yellow
    }

    $ok = Set-WuoRegistryValue -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" `
                               -Name "AllowTelemetry" -Value $level -Type DWord `
                               -Description "Уровень телеметрии" -Module "Privacy"

    if ($ok) {
        Write-Host "[OK] AllowTelemetry = $level" -ForegroundColor Green
        Write-Host "[INFO] Служба DiagTrack отдельно отключается через пункт 9 (Службы)" -ForegroundColor Yellow
        Write-Host "[INFO] Обновления и проверка лицензий продолжают работать" -ForegroundColor Yellow
    }
    return $ok
}

function Set-WuoAdvertisingId {
    Write-Host "`n[INFO] Рекламный идентификатор..." -ForegroundColor Cyan
    $ok = Set-WuoRegistryValue -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo" `
                             -Name "Enabled" -Value 0 -Type DWord -Description "Рекламный идентификатор"
    if ($ok) {
        Write-Host "[OK] Рекламный ID отключён (персонализация рекламы в приложениях)" -ForegroundColor Green
    }
    return $ok
}

function Set-WuoTailoredExperience {
    Write-Host "`n[INFO] Персонализация на основе диагностических данных..." -ForegroundColor Cyan
    $ok = Set-WuoRegistryValue -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy" `
                             -Name "TailoredExperiencesWithDiagnosticDataEnabled" -Value 0 -Type DWord `
                             -Description "Персонализированные предложения"
    if ($ok) {
        Write-Host "[OK] Персонализированные советы и предложения отключены" -ForegroundColor Green
    }
    return $ok
}

function Set-WuoFeedbackRequest {
    Write-Host "`n[INFO] Запросы обратной связи..." -ForegroundColor Cyan
    $ok = Set-WuoRegistryValue -Path "HKCU:\SOFTWARE\Microsoft\Siuf\Rules" `
                             -Name "NumberOfSIUFInPeriod" -Value 0 -Type DWord -Description "Частота запросов отзывов"
    if ($ok) {
        Write-Host "[OK] Автоматические запросы отзывов отключены" -ForegroundColor Green
    }
    return $ok
}

function Set-WuoLocationAccess {
    Write-Host "`n[INFO] Доступ к геолокации..." -ForegroundColor Cyan
    Write-Host "[WARNING] Отключение геолокации затронет погоду, карты и функцию 'Найти устройство'" -ForegroundColor Yellow

    $confirm = Confirm-WuoDangerousAction -Prompt "Отключить доступ к местоположению для системы? (y/n)"
    if (-not $confirm) { return }

    $ok = Set-WuoRegistryValue -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location" `
                             -Name "Value" -Value "Deny" -Type String -Description "Доступ к геолокации"
    if ($ok) {
        Write-Host "[OK] Доступ к геолокации запрещён" -ForegroundColor Green
        Write-Host "[INFO] 'Найти устройство' перестанет работать - это ожидаемое следствие" -ForegroundColor Yellow
    }
    return $ok
}

function Restore-WuoPrivacyDefault {
    <#
    .SYNOPSIS
        Возврат к поведению по умолчанию: удаление заданных нами значений
    #>

    Write-Host "`n[INFO] Возврат настроек конфиденциальности к значениям по умолчанию" -ForegroundColor Cyan
    Write-Host "Удаляются только параметры, задававшиеся политикой/переопределением." -ForegroundColor Gray

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "Продолжить? (y/n)"
    if (-not $confirm) { return }

    $targets = @(
        @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; Name = "AllowTelemetry"; Desc = "Телеметрия" },
        @{ Path = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; Name = "Enabled"; Desc = "Рекламный ID" },
        @{ Path = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy"; Name = "TailoredExperiencesWithDiagnosticDataEnabled"; Desc = "Персонализация" },
        @{ Path = "HKCU:\SOFTWARE\Microsoft\Siuf\Rules"; Name = "NumberOfSIUFInPeriod"; Desc = "Запросы отзывов" },
        @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location"; Name = "Value"; Desc = "Геолокация" }
    )

    $ok = 0
    foreach ($t in $targets) {
        if (Remove-WuoRegistryValue -Path $t.Path -Name $t.Name -Description $t.Desc) {
            Write-Host "[OK] $($t.Desc): значение удалено, управление возвращено ОС" -ForegroundColor Green
            $ok++
        }
    }

    Write-Host "`n[OK] Обработано параметров: $ok" -ForegroundColor Green
    Write-Host "[INFO] Часть настроек применится после выхода из системы" -ForegroundColor Yellow
}

function Invoke-PrivacyOptimization {
    <#
    .SYNOPSIS
        Пункт 12 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║              КОНФИДЕНЦИАЛЬНОСТЬ                                ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        $state = Get-WuoPrivacyState
        Write-Host "`nТекущее состояние:" -ForegroundColor Yellow
        Write-Host "  Редакция ОС:       $($state.Edition)" -ForegroundColor Gray
        Write-Host "  Телеметрия:        $($state.Telemetry)" -ForegroundColor White
        Write-Host "  Рекламный ID:      $($state.AdvertisingId)" -ForegroundColor White
        Write-Host "  Персонализация:    $($state.Tailored)" -ForegroundColor White
        Write-Host "  Запросы отзывов:   $($state.Feedback)" -ForegroundColor White
        Write-Host "  Геолокация:        $($state.Location)" -ForegroundColor White

        Write-Host "`n  1. Минимальный уровень телеметрии для этой редакции" -ForegroundColor White
        Write-Host "  2. Отключить рекламный идентификатор" -ForegroundColor White
        Write-Host "  3. Отключить персонализированные предложения" -ForegroundColor White
        Write-Host "  4. Отключить запросы обратной связи" -ForegroundColor White
        Write-Host "  5. Отключить доступ к геолокации (с предупреждением)" -ForegroundColor White
        Write-Host "  6. Применить пункты 1-4 (рекомендуемый набор)" -ForegroundColor White
        Write-Host "  7. Вернуть значения по умолчанию" -ForegroundColor White
        Write-Host "  8. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Set-WuoTelemetry }
            "2" { Set-WuoAdvertisingId }
            "3" { Set-WuoTailoredExperience }
            "4" { Set-WuoFeedbackRequest }
            "5" { Set-WuoLocationAccess }
            "6" {
                if (Test-WuoDryRun) { break }
                $confirm = Confirm-WuoDangerousAction -Prompt "`nПрименить пункты 1-4? (y/n)"
                if (-not $confirm) { break }
                $results = @()
                $results += Set-WuoTelemetry
                $results += Set-WuoAdvertisingId
                $results += Set-WuoTailoredExperience
                $results += Set-WuoFeedbackRequest
                if (@($results | Where-Object { $_ -eq $false }).Count -gt 0) {
                    Write-Host "`n[WARNING] Рекомендуемый набор применён частично - проверьте ошибки выше" -ForegroundColor Yellow
                }
                else {
                    Write-Host "`n[OK] Рекомендуемый набор применён. Откат: пункт 16 главного меню" -ForegroundColor Green
                }
            }
            "7" { Restore-WuoPrivacyDefault }
            "8" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

