<#
.SYNOPSIS
    Модуль измерения производительности
.DESCRIPTION
    Реальные метрики: загрузка CPU, память, процессы, место на диске, время загрузки ОС,
    детерминированный CPU-микротест. Несколько замеров, среднее и погрешность.
    Синтетический тест "скорости диска" удалён - он измерял кэш, а не накопитель.
    FPS не измеряется и не выдумывается.
#>

$script:BenchmarkSchema = "1.1"

function Get-WuoStandardDeviation {
    <#
    .SYNOPSIS
        Выборочное стандартное отклонение (n-1). При n<2 возвращает 0
    #>

    param([double[]]$Values)

    if ($null -eq $Values -or $Values.Count -lt 2) { return 0.0 }

    $mean = ($Values | Measure-Object -Average).Average
    $sum = 0.0
    foreach ($v in $Values) { $sum += [math]::Pow($v - $mean, 2) }
    return [math]::Round([math]::Sqrt($sum / ($Values.Count - 1)), 3)
}

function Get-WuoBenchmarkEnvironment {
    <#
    .SYNOPSIS
        Снимок условий измерения - нужен для честного сравнения до/после
    #>

    $env = @{
        Timestamp    = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        OsBuild      = 0
        CpuModel     = "Неизвестно"
        Cores        = 0
        Threads      = 0
        TotalRamGB   = 0
        PowerPlanGuid = $null
        PowerPlanName = $null
        IsAdmin      = [bool]$script:IsAdmin
        Profile      = [string]$script:CurrentProfile
        DeviceType   = "Неизвестно"
    }

    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $env.OsBuild = [int]$os.BuildNumber
        $env.TotalRamGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    }
    catch {}

    if ($script:SystemInfo) {
        if ($script:SystemInfo.CPUInfo) {
            $env.CpuModel = $script:SystemInfo.CPUInfo.Model
            $env.Cores = $script:SystemInfo.CPUInfo.Cores
            $env.Threads = $script:SystemInfo.CPUInfo.Threads
        }
        if ($script:SystemInfo.DeviceType) { $env.DeviceType = $script:SystemInfo.DeviceType }
    }

    if (Get-Command Get-WuoPowerPlan -ErrorAction SilentlyContinue) {
        try {
            $active = @(Get-WuoPowerPlan) | Where-Object { $_.Active } | Select-Object -First 1
            if ($active) {
                $env.PowerPlanGuid = $active.Guid
                $env.PowerPlanName = $active.Name
            }
        }
        catch {}
    }

    return $env
}

function Measure-WuoCpuIdle {
    <#
    .SYNOPSIS
        Загрузка CPU в простое: несколько выборок с интервалом
    #>

    param([int]$Samples = 10, [int]$IntervalMs = 1000)

    $values = @()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    for ($i = 0; $i -lt $Samples; $i++) {
        try {
            $load = (Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop |
                     Measure-Object -Property LoadPercentage -Average).Average
            if ($null -ne $load) {
                $values += [double]$load
                Write-Host ("    выборка {0}/{1}: {2}%" -f ($i + 1), $Samples, [math]::Round($load, 1)) -ForegroundColor Gray
            }
        }
        catch {}
        if ($i -lt ($Samples - 1)) { Start-Sleep -Milliseconds $IntervalMs }
    }

    $sw.Stop()

    if ($values.Count -eq 0) { return $null }

    return @{
        Mean        = [math]::Round(($values | Measure-Object -Average).Average, 2)
        Min         = [math]::Round(($values | Measure-Object -Minimum).Minimum, 2)
        Max         = [math]::Round(($values | Measure-Object -Maximum).Maximum, 2)
        StdDev      = Get-WuoStandardDeviation -Values $values
        SampleCount = $values.Count
        DurationSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        Raw         = $values
    }
}

function Measure-WuoMemoryUsage {
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $totalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
        $freeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
        $usedGB = [math]::Round($totalGB - $freeGB, 2)

        $commitLimitGB = [math]::Round($os.TotalVirtualMemorySize / 1MB, 2)
        $commitFreeGB = [math]::Round($os.FreeVirtualMemory / 1MB, 2)

        return @{
            TotalGB        = $totalGB
            UsedGB         = $usedGB
            FreeGB         = $freeGB
            UsedPercent    = if ($totalGB -gt 0) { [math]::Round(($usedGB / $totalGB) * 100, 2) } else { 0 }
            CommitLimitGB  = $commitLimitGB
            CommitUsedGB   = [math]::Round($commitLimitGB - $commitFreeGB, 2)
        }
    }
    catch { return $null }
}

function Measure-WuoProcessStat {
    try {
        $procs = @(Get-Process -ErrorAction Stop)
        $threads = 0; $handles = 0
        foreach ($p in $procs) {
            try { $threads += $p.Threads.Count } catch {}
            try { $handles += $p.HandleCount } catch {}
        }
        return @{
            ProcessCount = $procs.Count
            ThreadCount  = $threads
            HandleCount  = $handles
        }
    }
    catch { return $null }
}

function Measure-WuoSystemDriveSpace {
    <#
    .SYNOPSIS
        Свободное место на системном диске. DeviceID содержит двоеточие - сравниваем как есть
    #>

    try {
        $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction Stop
        if (-not $disk) { return $null }

        return @{
            Drive       = $env:SystemDrive
            TotalGB     = [math]::Round($disk.Size / 1GB, 2)
            FreeGB      = [math]::Round($disk.FreeSpace / 1GB, 2)
            FreePercent = if ($disk.Size -gt 0) { [math]::Round(($disk.FreeSpace / $disk.Size) * 100, 2) } else { 0 }
        }
    }
    catch { return $null }
}

function Measure-WuoBootTime {
    <#
    .SYNOPSIS
        Последняя реальная загрузка ОС из журнала Diagnostics-Performance (Event 100)
    #>

    $result = @{ Available = $false; Reason = ""; BootTimeSec = $null; MainPathSec = $null; PostBootSec = $null; StartupApps = $null; BootDate = $null }

    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = "Microsoft-Windows-Diagnostics-Performance/Operational"; Id = 100 } -MaxEvents 1 -ErrorAction Stop
    }
    catch {
        $result.Reason = "Журнал загрузки отключён, пуст или недоступен"
        return $result
    }

    try {
        $xml = [xml]$ev.ToXml()
        $data = @{}
        foreach ($node in $xml.GetElementsByTagName("Data")) {
            if ($node.Name) { $data[$node.Name] = $node.InnerText }
        }

        $bootMs = 0
        if (-not [int]::TryParse($data['BootTime'], [ref]$bootMs) -or $bootMs -le 0) {
            $result.Reason = "В событии нет распознаваемого поля BootTime"
            return $result
        }

        $mainMs = 0; $postMs = 0; $apps = 0
        [void][int]::TryParse($data['MainPathBootTime'], [ref]$mainMs)
        [void][int]::TryParse($data['BootPostBootTime'], [ref]$postMs)
        [void][int]::TryParse($data['BootNumStartupApps'], [ref]$apps)

        $result.Available = $true
        $result.BootTimeSec = [math]::Round($bootMs / 1000, 2)
        $result.MainPathSec = [math]::Round($mainMs / 1000, 2)
        $result.PostBootSec = [math]::Round($postMs / 1000, 2)
        $result.StartupApps = $apps
        $result.BootDate = $ev.TimeCreated.ToString("yyyy-MM-dd HH:mm")
        return $result
    }
    catch {
        $result.Reason = "Не удалось разобрать событие: $($_.Exception.Message)"
        return $result
    }
}

function Measure-WuoCpuWorkload {
    <#
    .SYNOPSIS
        Детерминированный CPU-тест: хэширование фиксированного буфера.
        Несколько прогонов, среднее и разброс. Результат зависит от схемы питания и температур
    #>

    param([int]$Runs = 3, [int]$Iterations = 400)

    $bufferSize = 1MB
    $buffer = New-Object byte[] $bufferSize
    for ($i = 0; $i -lt $bufferSize; $i++) { $buffer[$i] = [byte]($i % 251) }

    $durations = @()
    $sha = [System.Security.Cryptography.SHA256]::Create()

    try {
        for ($r = 0; $r -lt $Runs; $r++) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            for ($i = 0; $i -lt $Iterations; $i++) {
                $null = $sha.ComputeHash($buffer)
            }
            $sw.Stop()
            $ms = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
            $durations += $ms
            Write-Host ("    прогон {0}/{1}: {2} мс" -f ($r + 1), $Runs, $ms) -ForegroundColor Gray
            Start-Sleep -Milliseconds 300
        }
    }
    finally {
        $sha.Dispose()
    }

    if ($durations.Count -eq 0) { return $null }

    $mean = [math]::Round(($durations | Measure-Object -Average).Average, 1)
    $std = Get-WuoStandardDeviation -Values $durations

    return @{
        MeanMs      = $mean
        StdDevMs    = $std
        MinMs       = ($durations | Measure-Object -Minimum).Minimum
        MaxMs       = ($durations | Measure-Object -Maximum).Maximum
        Runs        = $durations.Count
        Iterations  = $Iterations
        BufferMB    = 1
        Raw         = $durations
        ThroughputMBps = if ($mean -gt 0) { [math]::Round(($Iterations * 1) / ($mean / 1000), 1) } else { 0 }
    }
}

function Invoke-WuoBenchmark {
    <#
    .SYNOPSIS
        Полный замер с сохранением в reports/
    #>

    param([Parameter(Mandatory=$true)][ValidateSet("BEFORE", "AFTER")][string]$Phase)

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         ЗАМЕР ПРОИЗВОДИТЕЛЬНОСТИ: $Phase                            ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Write-Host "`nУсловия корректного сравнения:" -ForegroundColor Yellow
    Write-Host "  - Закройте приложения, браузеры, игры и лаунчеры" -ForegroundColor White
    Write-Host "  - Не запускайте другие тяжёлые задачи во время замера" -ForegroundColor White
    Write-Host "  - Для BEFORE и AFTER держите одинаковую фоновую нагрузку" -ForegroundColor White
    Write-Host "  - Дайте системе остыть после предыдущих тестов" -ForegroundColor White
    Write-Host "`nЗаймёт примерно 25-40 секунд." -ForegroundColor Gray

    $confirm = Read-Host "`nНачать замер? (y/n)"
    if ($confirm -ne 'y') { return }

    $environment = Get-WuoBenchmarkEnvironment

    Write-Host "`n[1/6] Загрузка CPU в простое..." -ForegroundColor Cyan
    $cpuIdle = Measure-WuoCpuIdle -Samples 10 -IntervalMs 1000
    if ($cpuIdle) {
        Write-Host "  Среднее: $($cpuIdle.Mean)% ± $($cpuIdle.StdDev) (мин $($cpuIdle.Min), макс $($cpuIdle.Max))" -ForegroundColor Green
        if ($cpuIdle.Mean -gt 20) {
            Write-Host "  [WARNING] Простой не спокойный (>20%) - сравнение будет неточным" -ForegroundColor Yellow
        }
    }
    else { Write-Host "  [ОШИБКА] Счётчик CPU недоступен" -ForegroundColor Red }

    Write-Host "`n[2/6] Память..." -ForegroundColor Cyan
    $memory = Measure-WuoMemoryUsage
    if ($memory) { Write-Host "  Занято $($memory.UsedGB) ГБ из $($memory.TotalGB) ГБ ($($memory.UsedPercent)%), commit $($memory.CommitUsedGB)/$($memory.CommitLimitGB) ГБ" -ForegroundColor Green }
    else { Write-Host "  [ОШИБКА] Данные памяти недоступны" -ForegroundColor Red }

    Write-Host "`n[3/6] Процессы, потоки, дескрипторы..." -ForegroundColor Cyan
    $processes = Measure-WuoProcessStat
    if ($processes) { Write-Host "  Процессов: $($processes.ProcessCount) | Потоков: $($processes.ThreadCount) | Дескрипторов: $($processes.HandleCount)" -ForegroundColor Green }

    Write-Host "`n[4/6] Свободное место на системном диске..." -ForegroundColor Cyan
    $space = Measure-WuoSystemDriveSpace
    if ($space) { Write-Host "  $($space.Drive) : $($space.FreeGB) ГБ свободно из $($space.TotalGB) ГБ" -ForegroundColor Green }
    else { Write-Host "  [ОШИБКА] Данные диска недоступны" -ForegroundColor Red }

    Write-Host "`n[5/6] Время загрузки ОС (из журнала Windows)..." -ForegroundColor Cyan
    $boot = Measure-WuoBootTime
    if ($boot.Available) { Write-Host "  Загрузка $($boot.BootDate): $($boot.BootTimeSec) сек (автозагрузка: $($boot.StartupApps) прил.)" -ForegroundColor Green }
    else { Write-Host "  [INFO] Недоступно: $($boot.Reason). Значение не подставляется" -ForegroundColor Yellow }

    Write-Host "`n[6/6] CPU-микротест (SHA256, детерминированная нагрузка)..." -ForegroundColor Cyan
    $workload = Measure-WuoCpuWorkload -Runs 3 -Iterations 400
    if ($workload) { Write-Host "  Среднее: $($workload.MeanMs) мс ± $($workload.StdDevMs) (разброс $($workload.MinMs)-$($workload.MaxMs))" -ForegroundColor Green }

    $report = @{
        Schema      = $script:BenchmarkSchema
        Phase       = $Phase
        Environment = $environment
        Metrics     = @{
            CpuIdle      = $cpuIdle
            Memory       = $memory
            Processes    = $processes
            SystemDrive  = $space
            BootTime     = $boot
            CpuWorkload  = $workload
        }
        Notes       = @(
            "Синтетический тест скорости диска не выполняется: чтение через файловый API попадает в кэш ОС.",
            "Для скорости накопителя используйте внешние инструменты (например, дисковый бенчмарк производителя).",
            "FPS не измеряется: универсальный системный тест не может достоверно измерить FPS в играх.",
            "CPU-микротест зависит от схемы питания, турбо-режима и температуры."
        )
    }

    $reportsPath = Join-Path $script:RootPath "reports"
    if (-not (Test-Path $reportsPath)) { New-Item -ItemType Directory -Path $reportsPath -Force | Out-Null }

    $file = Join-Path $reportsPath ("benchmark_{0}_{1}.json" -f $Phase, (Get-Date -Format "yyyyMMdd_HHmmss"))

    try {
        $report | ConvertTo-Json -Depth 8 | Out-File -FilePath $file -Encoding UTF8 -ErrorAction Stop
        Write-Host "`n[OK] Результат сохранён: $file" -ForegroundColor Green
        Write-Log -Level "SUCCESS" -Module "Benchmark" -Operation "RunBenchmark" -Status "SUCCESS" -Message "$Phase : $file"
    }
    catch {
        Write-Host "`n[ОШИБКА] Не удалось сохранить результат: $_" -ForegroundColor Red
        Write-Log -Level "ERROR" -Module "Benchmark" -Operation "RunBenchmark" -Status "FAILED" -Message $_.Exception.Message
    }

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Get-WuoBenchmarkFile {
    param([string]$Phase)

    $reportsPath = Join-Path $script:RootPath "reports"
    if (-not (Test-Path $reportsPath)) { return @() }

    $filter = if ($Phase) { "benchmark_$Phase`_*.json" } else { "benchmark_*.json" }

    return @(Get-ChildItem -Path $reportsPath -Filter $filter -ErrorAction SilentlyContinue |
             Sort-Object LastWriteTime -Descending)
}

function Select-WuoBenchmarkFile {
    param([string]$Phase)

    $files = @(Get-WuoBenchmarkFile -Phase $Phase)
    if ($files.Count -eq 0) {
        Write-Host "[ОШИБКА] Нет замеров $Phase. Сначала выполните замер." -ForegroundColor Red
        return $null
    }

    Write-Host "`nЗамеры $Phase (новые сверху):" -ForegroundColor Cyan
    $show = [math]::Min(10, $files.Count)
    for ($i = 0; $i -lt $show; $i++) {
        Write-Host "  $($i + 1). $($files[$i].LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')) - $($files[$i].Name)" -ForegroundColor White
    }

    $choice = Read-Host "`nНомер (Enter - самый новый, 0 - отмена)"
    if ([string]::IsNullOrWhiteSpace($choice)) { return $files[0].FullName }

    $index = 0
    if (-not [int]::TryParse($choice, [ref]$index)) {
        Write-Host "[ОШИБКА] Нужно число" -ForegroundColor Red
        return $null
    }
    if ($index -eq 0) { return $null }
    if ($index -lt 1 -or $index -gt $show) { Write-Host "[ОШИБКА] Неверный номер" -ForegroundColor Red; return $null }

    return $files[$index - 1].FullName
}

function Compare-WuoBenchmark {
    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         СРАВНЕНИЕ ДО / ПОСЛЕ                                   ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    $beforePath = Select-WuoBenchmarkFile -Phase "BEFORE"
    if (-not $beforePath) { return }
    $afterPath = Select-WuoBenchmarkFile -Phase "AFTER"
    if (-not $afterPath) { return }

    try {
        $before = Get-Content $beforePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $after = Get-Content $afterPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось прочитать замеры: $_" -ForegroundColor Red
        return
    }

    Write-Host "`n[Условия]" -ForegroundColor Yellow
    Write-Host ("  {0,-22} {1,-28} {2}" -f "", "ДО", "ПОСЛЕ") -ForegroundColor Gray
    Write-Host ("  {0,-22} {1,-28} {2}" -f "Время", $before.Environment.Timestamp, $after.Environment.Timestamp) -ForegroundColor White
    Write-Host ("  {0,-22} {1,-28} {2}" -f "Схема питания", $before.Environment.PowerPlanName, $after.Environment.PowerPlanName) -ForegroundColor White
    Write-Host ("  {0,-22} {1,-28} {2}" -f "Профиль", $before.Environment.Profile, $after.Environment.Profile) -ForegroundColor White

    if ($before.Environment.PowerPlanGuid -ne $after.Environment.PowerPlanGuid) {
        Write-Host "`n  [WARNING] Схема питания различается - CPU-тесты несопоставимы напрямую" -ForegroundColor Yellow
    }
    if ($before.Environment.CpuModel -ne $after.Environment.CpuModel) {
        Write-Host "  [WARNING] Разные процессоры - сравнение некорректно" -ForegroundColor Red
    }

    Write-Host "`n[Метрики]" -ForegroundColor Yellow
    Write-Host ("{0,-30} {1,14} {2,14} {3,14}  {4}" -f "Показатель", "ДО", "ПОСЛЕ", "Разница", "Оценка") -ForegroundColor Gray
    Write-Host ("-" * 92) -ForegroundColor Gray

    $rows = @(
        @{ Label = "CPU простой, %";        B = $before.Metrics.CpuIdle.Mean;      A = $after.Metrics.CpuIdle.Mean;      Sd = $before.Metrics.CpuIdle.StdDev;      Asd = $after.Metrics.CpuIdle.StdDev;      Better = "lower" },
        @{ Label = "RAM занято, ГБ";        B = $before.Metrics.Memory.UsedGB;     A = $after.Metrics.Memory.UsedGB;     Sd = 0; Asd = 0; Better = "lower" },
        @{ Label = "RAM занято, %";         B = $before.Metrics.Memory.UsedPercent; A = $after.Metrics.Memory.UsedPercent; Sd = 0; Asd = 0; Better = "lower" },
        @{ Label = "Commit, ГБ";            B = $before.Metrics.Memory.CommitUsedGB; A = $after.Metrics.Memory.CommitUsedGB; Sd = 0; Asd = 0; Better = "lower" },
        @{ Label = "Процессов";             B = $before.Metrics.Processes.ProcessCount; A = $after.Metrics.Processes.ProcessCount; Sd = 0; Asd = 0; Better = "lower" },
        @{ Label = "Потоков";               B = $before.Metrics.Processes.ThreadCount; A = $after.Metrics.Processes.ThreadCount; Sd = 0; Asd = 0; Better = "lower" },
        @{ Label = "Свободно на диске, ГБ"; B = $before.Metrics.SystemDrive.FreeGB; A = $after.Metrics.SystemDrive.FreeGB; Sd = 0; Asd = 0; Better = "higher" },
        @{ Label = "CPU-тест, мс";          B = $before.Metrics.CpuWorkload.MeanMs; A = $after.Metrics.CpuWorkload.MeanMs; Sd = $before.Metrics.CpuWorkload.StdDevMs; Asd = $after.Metrics.CpuWorkload.StdDevMs; Better = "lower" }
    )

    foreach ($r in $rows) {
        if ($null -eq $r.B -or $null -eq $r.A) {
            Write-Host ("{0,-30} {1,14} {2,14} {3,14}  {4}" -f $r.Label, "н/д", "н/д", "-", "нет данных") -ForegroundColor Gray
            continue
        }

        $delta = [math]::Round([double]$r.A - [double]$r.B, 3)
        $noise = [math]::Round(([double]$r.Sd + [double]$r.Asd), 3)

        $verdict = "без изменений"
        $color = "Gray"

        if ($noise -gt 0 -and [math]::Abs($delta) -le $noise) {
            $verdict = "в пределах погрешности"
            $color = "Yellow"
        }
        elseif ($delta -ne 0) {
            $improved = if ($r.Better -eq "lower") { $delta -lt 0 } else { $delta -gt 0 }
            if ($improved) { $verdict = "лучше"; $color = "Green" }
            else { $verdict = "хуже"; $color = "Red" }
        }

        $deltaText = if ($delta -gt 0) { "+$delta" } else { "$delta" }
        Write-Host ("{0,-30} {1,14} {2,14} {3,14}  {4}" -f $r.Label, $r.B, $r.A, $deltaText, $verdict) -ForegroundColor $color
    }

    # Время загрузки - отдельный блок, это разные сеансы ОС
    Write-Host "`n[Время загрузки ОС]" -ForegroundColor Yellow
    if ($before.Metrics.BootTime.Available -and $after.Metrics.BootTime.Available) {
        Write-Host "  ДО:    $($before.Metrics.BootTime.BootTimeSec) сек (загрузка $($before.Metrics.BootTime.BootDate))" -ForegroundColor White
        Write-Host "  ПОСЛЕ: $($after.Metrics.BootTime.BootTimeSec) сек (загрузка $($after.Metrics.BootTime.BootDate))" -ForegroundColor White
        Write-Host "  [INFO] Это разные запуски ОС. Для вывода нужно несколько перезагрузок до и после" -ForegroundColor Yellow
    }
    else {
        Write-Host "  Данные журнала загрузки недоступны хотя бы в одном замере" -ForegroundColor Gray
    }

    Write-Host "`n[Как читать]" -ForegroundColor Cyan
    Write-Host "  'В пределах погрешности' = разница меньше суммы стандартных отклонений замеров" -ForegroundColor Gray
    Write-Host "  Уменьшение числа процессов само по себе не означает рост FPS" -ForegroundColor Gray
    Write-Host "  FPS измеряйте во внешних игровых бенчмарках - эта программа их не подменяет" -ForegroundColor Gray

    Write-Log -Level "INFO" -Module "Benchmark" -Operation "Compare" -Status "SUCCESS" -Message "$beforePath vs $afterPath"

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Export-WuoBenchmarkReport {
    Write-Host "`n[INFO] Экспорт текстового отчёта..." -ForegroundColor Cyan

    $beforePath = Select-WuoBenchmarkFile -Phase "BEFORE"
    if (-not $beforePath) { return }
    $afterPath = Select-WuoBenchmarkFile -Phase "AFTER"
    if (-not $afterPath) { return }

    try {
        $b = Get-Content $beforePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $a = Get-Content $afterPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        Write-Host "[ОШИБКА] Чтение замеров не удалось: $_" -ForegroundColor Red
        return
    }

    $lines = @()
    $lines += "WINDOWS ULTIMATE OPTIMIZER - ОТЧЁТ О ЗАМЕРАХ"
    $lines += "Сформирован: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    $lines += "Версия программы: $($script:Version) | Схема данных: $($script:BenchmarkSchema)"
    $lines += ""
    $lines += "УСЛОВИЯ"
    $lines += ("  ДО:    {0} | схема питания: {1} | профиль: {2}" -f $b.Environment.Timestamp, $b.Environment.PowerPlanName, $b.Environment.Profile)
    $lines += ("  ПОСЛЕ: {0} | схема питания: {1} | профиль: {2}" -f $a.Environment.Timestamp, $a.Environment.PowerPlanName, $a.Environment.Profile)
    $lines += ("  CPU: {0} | ядер/потоков: {1}/{2} | RAM: {3} ГБ" -f $b.Environment.CpuModel, $b.Environment.Cores, $b.Environment.Threads, $b.Environment.TotalRamGB)
    $lines += ""
    $lines += "МЕТРИКИ (среднее ± стандартное отклонение, где применимо)"

    function Add-MetricLine($label, $bv, $av, $bsd, $asd) {
        if ($null -eq $bv -or $null -eq $av) {
            return ("  {0,-30} {1}" -f $label, "нет данных")
        }
        $delta = [math]::Round([double]$av - [double]$bv, 3)
        $bText = if ($bsd) { "$bv ± $bsd" } else { "$bv" }
        $aText = if ($asd) { "$av ± $asd" } else { "$av" }
        return ("  {0,-30} ДО: {1,-18} ПОСЛЕ: {2,-18} разница: {3}" -f $label, $bText, $aText, $delta)
    }

    $lines += Add-MetricLine "CPU простой, %" $b.Metrics.CpuIdle.Mean $a.Metrics.CpuIdle.Mean $b.Metrics.CpuIdle.StdDev $a.Metrics.CpuIdle.StdDev
    $lines += Add-MetricLine "RAM занято, ГБ" $b.Metrics.Memory.UsedGB $a.Metrics.Memory.UsedGB $null $null
    $lines += Add-MetricLine "RAM занято, %" $b.Metrics.Memory.UsedPercent $a.Metrics.Memory.UsedPercent $null $null
    $lines += Add-MetricLine "Commit, ГБ" $b.Metrics.Memory.CommitUsedGB $a.Metrics.Memory.CommitUsedGB $null $null
    $lines += Add-MetricLine "Процессов" $b.Metrics.Processes.ProcessCount $a.Metrics.Processes.ProcessCount $null $null
    $lines += Add-MetricLine "Потоков" $b.Metrics.Processes.ThreadCount $a.Metrics.Processes.ThreadCount $null $null
    $lines += Add-MetricLine "Свободно на диске, ГБ" $b.Metrics.SystemDrive.FreeGB $a.Metrics.SystemDrive.FreeGB $null $null
    $lines += Add-MetricLine "CPU-тест, мс" $b.Metrics.CpuWorkload.MeanMs $a.Metrics.CpuWorkload.MeanMs $b.Metrics.CpuWorkload.StdDevMs $a.Metrics.CpuWorkload.StdDevMs
    $lines += ""
    $lines += "ВРЕМЯ ЗАГРУЗКИ ОС"
    if ($b.Metrics.BootTime.Available) { $lines += "  ДО:    $($b.Metrics.BootTime.BootTimeSec) сек ($($b.Metrics.BootTime.BootDate))" } else { $lines += "  ДО:    нет данных ($($b.Metrics.BootTime.Reason))" }
    if ($a.Metrics.BootTime.Available) { $lines += "  ПОСЛЕ: $($a.Metrics.BootTime.BootTimeSec) сек ($($a.Metrics.BootTime.BootDate))" } else { $lines += "  ПОСЛЕ: нет данных ($($a.Metrics.BootTime.Reason))" }
    $lines += ""
    $lines += "ОГРАНИЧЕНИЯ"
    foreach ($n in $a.Notes) { $lines += "  - $n" }
    $lines += "  - Разница меньше суммы стандартных отклонений считается погрешностью."
    $lines += "  - Гарантий прироста FPS программа не даёт."

    $reportsPath = Join-Path $script:RootPath "reports"
    $out = Join-Path $reportsPath ("benchmark_report_{0}.txt" -f (Get-Date -Format "yyyyMMdd_HHmmss"))

    try {
        $lines -join "`r`n" | Out-File -FilePath $out -Encoding UTF8 -ErrorAction Stop
        Write-Host "[OK] Отчёт сохранён: $out" -ForegroundColor Green
        Write-Log -Level "SUCCESS" -Module "Benchmark" -Operation "ExportReport" -Status "SUCCESS" -Message $out
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось сохранить отчёт: $_" -ForegroundColor Red
    }

    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Show-WuoBenchmarkHistory {
    Write-Host "`n[История замеров]" -ForegroundColor Cyan

    $files = @(Get-WuoBenchmarkFile)
    if ($files.Count -eq 0) {
        Write-Host "[INFO] Замеров пока нет" -ForegroundColor Yellow
        return
    }

    Write-Host ("{0,-4} {1,-20} {2,-8} {3,12} {4,12}" -f "№", "Дата", "Фаза", "CPU idle %", "CPU-тест мс") -ForegroundColor Yellow
    Write-Host ("-" * 62) -ForegroundColor Gray

    $show = [math]::Min(20, $files.Count)
    for ($i = 0; $i -lt $show; $i++) {
        try {
            $d = Get-Content $files[$i].FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $idle = if ($d.Metrics.CpuIdle) { $d.Metrics.CpuIdle.Mean } else { "н/д" }
            $work = if ($d.Metrics.CpuWorkload) { $d.Metrics.CpuWorkload.MeanMs } else { "н/д" }
            Write-Host ("{0,-4} {1,-20} {2,-8} {3,12} {4,12}" -f ($i + 1), $d.Environment.Timestamp, $d.Phase, $idle, $work) -ForegroundColor White
        }
        catch {
            Write-Host ("{0,-4} {1}" -f ($i + 1), "$($files[$i].Name) - файл повреждён") -ForegroundColor Red
        }
    }

    Write-Host "`nВсего файлов: $($files.Count)" -ForegroundColor Cyan
    Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

function Invoke-Benchmark {
    <#
    .SYNOPSIS
        Пункт 14 главного меню
    #>

    while ($true) {
        Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
        Write-Host "║         ИЗМЕРЕНИЕ ПРОИЗВОДИТЕЛЬНОСТИ                           ║" -ForegroundColor Cyan
        Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

        Write-Host "`n  1. Замер ДО оптимизации (BEFORE)" -ForegroundColor White
        Write-Host "  2. Замер ПОСЛЕ оптимизации (AFTER)" -ForegroundColor White
        Write-Host "  3. Сравнить ДО и ПОСЛЕ" -ForegroundColor White
        Write-Host "  4. Экспорт текстового отчёта" -ForegroundColor White
        Write-Host "  5. История замеров" -ForegroundColor White
        Write-Host "  6. Что измеряется и что нет" -ForegroundColor White
        Write-Host "  7. Назад в главное меню" -ForegroundColor White

        $choice = Read-Host "`nВаш выбор"

        switch ($choice) {
            "1" { Invoke-WuoBenchmark -Phase "BEFORE" }
            "2" { Invoke-WuoBenchmark -Phase "AFTER" }
            "3" { Compare-WuoBenchmark }
            "4" { Export-WuoBenchmarkReport }
            "5" { Show-WuoBenchmarkHistory }
            "6" {
                Write-Host "`n[Измеряется]" -ForegroundColor Green
                Write-Host "  Загрузка CPU в простое (10 выборок, среднее и разброс)" -ForegroundColor White
                Write-Host "  Память: занято, свободно, commit" -ForegroundColor White
                Write-Host "  Число процессов, потоков, дескрипторов" -ForegroundColor White
                Write-Host "  Свободное место на системном диске" -ForegroundColor White
                Write-Host "  Время загрузки ОС из журнала Windows (если журнал включён)" -ForegroundColor White
                Write-Host "  Детерминированный CPU-микротест (3 прогона)" -ForegroundColor White
                Write-Host "`n[Не измеряется]" -ForegroundColor Yellow
                Write-Host "  FPS в играх - нужен внешний игровой бенчмарк" -ForegroundColor White
                Write-Host "  Скорость SSD/HDD - файловый API меряет кэш, а не накопитель" -ForegroundColor White
                Write-Host "  Температура и частоты GPU - нужны утилиты производителя" -ForegroundColor White
                Write-Host "`nНажмите любую клавишу..." -ForegroundColor Gray
                try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
            }
            "7" { return }
            default { Write-Host "[ОШИБКА] Неверный выбор!" -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

