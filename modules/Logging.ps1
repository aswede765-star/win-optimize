<#
.SYNOPSIS
    Модуль логирования
.DESCRIPTION
    Централизованная система логирования всех операций, общие помощники оформления
#>

# Ширина всех рамок интерфейса. Держим её в одном месте, чтобы строки не разъезжались
$script:WuoBoxWidth = 64

function Write-WuoBoxLine {
    <#
    .SYNOPSIS
        Строка внутри рамки: обрезает или дополняет текст до ширины рамки
    #>

    param(
        [string]$Text = "",
        [string]$Color = "White",
        [int]$Width = 64,
        [switch]$Center,
        [string]$Vertical = "║"
    )

    if ($null -eq $Text) { $Text = "" }
    if ($Text.Length -gt $Width) {
        $keep = [math]::Max(0, $Width - 2)
        $Text = $Text.Substring(0, $keep) + ".."
    }

    if ($Center) {
        $pad = $Width - $Text.Length
        $left = [int][math]::Floor($pad / 2)
        $right = $pad - $left
        $body = (" " * $left) + $Text + (" " * $right)
    }
    else {
        $body = $Text.PadRight($Width)
    }

    Write-Host ($Vertical + $body + $Vertical) -ForegroundColor $Color
}

function Write-WuoBanner {
    <#
    .SYNOPSIS
        Единый трёхстрочный заголовок раздела
    #>

    param(
        [string]$Title = "",
        [string]$Color = "Cyan",
        [switch]$LeadingNewLine
    )

    $width = $script:WuoBoxWidth
    if ($null -eq $Title) { $Title = "" }
    if ($Title.Length -gt $width) {
        $keep = [math]::Max(0, $width - 2)
        $Title = $Title.Substring(0, $keep) + ".."
    }

    $pad = $width - $Title.Length
    $left = [int][math]::Floor($pad / 2)
    $right = $pad - $left

    if ($LeadingNewLine) { Write-Host "" }
    Write-Host ("╔" + ("═" * $width) + "╗") -ForegroundColor $Color
    Write-Host ("║" + (" " * $left) + $Title + (" " * $right) + "║") -ForegroundColor $Color
    Write-Host ("╚" + ("═" * $width) + "╝") -ForegroundColor $Color
}

function Confirm-WuoDangerousAction {
    <#
    .SYNOPSIS
        Единая точка подтверждения опасных операций.
        Учитывает настройку safety.confirmDangerousOperations:
        если подтверждения отключены, действие выполняется без вопроса
    #>

    param([string]$Prompt = "Продолжить? (y/n)")

    if ($script:Config -and $script:Config.safety -and $script:Config.safety.confirmDangerousOperations -eq $false) {
        Write-Host "[INFO] Подтверждения отключены в настройках - действие выполняется" -ForegroundColor Yellow
        return $true
    }

    $answer = Read-Host $Prompt
    $answer = [string]$answer
    return ($answer.Trim().ToLowerInvariant() -in @('y', 'yes', 'д', 'да'))
}

# Общие помощники вынесены в обязательный модуль: они нужны даже если
# модули Gaming/Performance отключены в настройках
function Test-AdminRequired {
    <#
    .SYNOPSIS
        Проверка прав для системных операций
    #>
    if (-not $script:IsAdmin) {
        Write-Host "[ОШИБКА] Требуются права администратора для этой операции" -ForegroundColor Red
        Write-Host "[INFO] Перезапустите Start.bat с повышением прав" -ForegroundColor Yellow
        return $false
    }
    return $true
}

function Test-WuoDryRun {
    <#
    .SYNOPSIS
        Режим предпросмотра: изменения не применяются
    #>
    if ($script:Config -and $script:Config.safety -and $script:Config.safety.dryRunMode) {
        Write-Host "[DRY RUN] Изменения не применяются (режим предпросмотра)" -ForegroundColor Yellow
        return $true
    }
    return $false
}

function Initialize-Logging {
    <#
    .SYNOPSIS
        Инициализация системы логирования
    #>

    $logsPath = Join-Path $script:RootPath "logs"
    if (-not (Test-Path $logsPath)) {
        New-Item -ItemType Directory -Path $logsPath -Force | Out-Null
    }

    $script:LogPath = Join-Path $logsPath "optimizer_$(Get-Date -Format 'yyyy-MM-dd').log"
    Write-Host "[OK] Система логирования инициализирована" -ForegroundColor Green
}

function Write-Log {
    <#
    .SYNOPSIS
        Запись сообщения в лог
    .PARAMETER Level
        Уровень: INFO, WARNING, ERROR, SUCCESS
    .PARAMETER Module
        Название модуля
    .PARAMETER Operation
        Название операции
    .PARAMETER Status
        Статус выполнения
    .PARAMETER Message
        Текст сообщения
    .PARAMETER OriginalValue
        Исходное значение (опционально)
    .PARAMETER NewValue
        Новое значение (опционально)
    #>

    param(
        [Parameter(Mandatory=$true)]
        [ValidateSet("INFO", "WARNING", "ERROR", "SUCCESS")]
        [string]$Level,

        [Parameter(Mandatory=$true)]
        [string]$Module,

        [Parameter(Mandatory=$true)]
        [string]$Operation,

        [Parameter(Mandatory=$true)]
        [string]$Status,

        [Parameter(Mandatory=$false)]
        [string]$Message = "",

        [Parameter(Mandatory=$false)]
        [string]$OriginalValue = "",

        [Parameter(Mandatory=$false)]
        [string]$NewValue = ""
    )

    # Если логирование отключено в конфиге - выходим
    if ($script:Config -and $script:Config.logging -and $script:Config.logging.enabled -eq $false) {
        return
    }

    # Если путь к логу не инициализирован - инициализируем
    if (-not $script:LogPath) {
        try { Initialize-Logging } catch { return }
    }

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

    $logLine = "[$timestamp] [$Level] [$Module] [$Operation] [$Status]"
    if ($Message)       { $logLine += " $Message" }
    if ($OriginalValue) { $logLine += " | Было: $OriginalValue" }
    if ($NewValue)      { $logLine += " | Стало: $NewValue" }

    # Явный FileShare.ReadWrite: параллельные процессы (и автотест) должны
    # читать лог, пока в него пишут. Add-Content держит файл жёстче и даёт IO-ошибку
    $encoded = (New-Object System.Text.UTF8Encoding($false)).GetBytes($logLine + [Environment]::NewLine)
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        try {
            $stream = New-Object System.IO.FileStream($script:LogPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try { $stream.Write($encoded, 0, $encoded.Length); $stream.Flush() }
            finally { $stream.Dispose() }
            break
        }
        catch {
            if ($attempt -ge 4) { return }
            Start-Sleep -Milliseconds 50
        }
    }

    # Ротация по размеру файла
    try {
        $rotationOn = $true
        $maxSizeMB = 10

        if ($script:Config -and $script:Config.logging) {
            if ($null -ne $script:Config.logging.rotationEnabled) { $rotationOn = $script:Config.logging.rotationEnabled }
            if ($script:Config.logging.maxLogSizeMB) {
                $parsed = [double]0
                if ([double]::TryParse([string]$script:Config.logging.maxLogSizeMB, [ref]$parsed) -and $parsed -gt 0) {
                    $maxSizeMB = $parsed
                }
            }
        }

        if ($rotationOn -and (Test-Path $script:LogPath)) {
            $fileSizeMB = (Get-Item $script:LogPath).Length / 1MB
            if ($fileSizeMB -gt $maxSizeMB) { Rotate-Logs }
        }
    }
    catch {}
}

function Rotate-Logs {
    <#
    .SYNOPSIS
        Ротация старых логов: архивирует текущий и чистит старые файлы
    #>

    $logsPath = Join-Path $script:RootPath "logs"
    if (-not (Test-Path $logsPath)) { return }

    # Архивируем переполненный текущий лог
    try {
        if ($script:LogPath -and (Test-Path $script:LogPath)) {
            $archiveName = "optimizer_$(Get-Date -Format 'yyyy-MM-dd_HHmmss_fff').log"
            $archivePath = Join-Path $logsPath $archiveName
            if ($archivePath -ne $script:LogPath) {
                Move-Item -Path $script:LogPath -Destination $archivePath -Force -ErrorAction Stop
            }
        }
    }
    catch { return }

    # Оставляем только 30 последних файлов
    $logFiles = Get-ChildItem -Path $logsPath -Filter "*.log" -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending

    if ($logFiles.Count -gt 30) {
        $logFiles | Select-Object -Skip 30 | ForEach-Object {
            try { Remove-Item $_.FullName -Force -ErrorAction Stop } catch {}
        }
    }
}

function Get-LogEntries {
    <#
    .SYNOPSIS
        Получение записей из лога с фильтрацией
    #>

    param(
        [string]$Level,
        [string]$Module,
        [int]$LastN = 100
    )

    if (-not $script:LogPath -or -not (Test-Path $script:LogPath)) {
        return @()
    }

    $entries = Get-Content $script:LogPath -Encoding UTF8 -ErrorAction SilentlyContinue

    if ($Level)  { $entries = $entries | Where-Object { $_ -match "\[$Level\]" } }
    if ($Module) { $entries = $entries | Where-Object { $_ -match "\[$Module\]" } }

    return $entries | Select-Object -Last $LastN
}

function Show-ChangeHistory {
    <#
    .SYNOPSIS
        Пункт 15 главного меню - история изменений самой программы и журнал действий.
        Живёт в модуле логирования, чтобы история не зависела от модуля обновлений
    #>

    Write-WuoBanner -Title "ИСТОРИЯ ИЗМЕНЕНИЙ" -LeadingNewLine

    Write-Host "`n  1. CHANGELOG программы" -ForegroundColor White
    Write-Host "  2. Журнал выполненных операций (последние 40 записей)" -ForegroundColor White
    Write-Host "  3. Только ошибки и предупреждения" -ForegroundColor White
    Write-Host "  0. Назад" -ForegroundColor White

    $choice = Read-Host "`nВыбор"

    switch ($choice) {
        "1" {
            $path = Join-Path $script:RootPath "CHANGELOG.md"
            if (Test-Path $path) {
                Get-Content $path -Encoding UTF8 | ForEach-Object { Write-Host $_ -ForegroundColor White }
            }
            else {
                Write-Host "`n[INFO] Файл CHANGELOG.md отсутствует" -ForegroundColor Yellow
                Write-Host "Текущая версия: $($script:Version)" -ForegroundColor White
            }
        }
        "2" {
            $entries = @(Get-LogEntries -LastN 40)
            if ($entries.Count -eq 0) { Write-Host "`n[INFO] Журнал пуст" -ForegroundColor Yellow }
            else { Write-Host ""; foreach ($e in $entries) { Write-Host $e -ForegroundColor Gray } }
        }
        "3" {
            $entries = @(Get-LogEntries -LastN 400 | Where-Object { $_ -match '\[ERROR\]' -or $_ -match '\[WARNING\]' } | Select-Object -Last 40)
            if ($entries.Count -eq 0) { Write-Host "`n[OK] Ошибок и предупреждений нет" -ForegroundColor Green }
            else { Write-Host ""; foreach ($e in $entries) { Write-Host $e -ForegroundColor Yellow } }
        }
        default { return }
    }

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}
