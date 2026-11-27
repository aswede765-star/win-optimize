<#
.SYNOPSIS
    Модуль диагностики системы
.DESCRIPTION
    Сбор информации об ОС, CPU, RAM, GPU, накопителях, плате, типе устройства
#>

function Get-SystemInfo {
    <#
    .SYNOPSIS
        Полная диагностика. Каждый блок независим - сбой одного не роняет остальные
    #>

    return @{
        WindowsVersion = Get-WindowsVersion
        CPUInfo        = Get-CPUInfo
        RAMInfo        = Get-RAMInfo
        GPUs           = Get-GPUInfo
        Storage        = Get-StorageInfo
        Motherboard    = Get-MotherboardInfo
        DeviceType     = Get-DeviceType
        PowerPlan      = Get-CurrentPowerPlan
        IsAdmin        = $script:IsAdmin
    }
}

function Get-WindowsVersion {
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $build = $os.BuildNumber

        # Marketing-версия (10/11) определяется по билду
        $marketing = if ([int]$build -ge 22000) { "Windows 11" } else { "Windows 10" }

        $displayVersion = ""
        try {
            $reg = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction Stop
            if ($reg.DisplayVersion) { $displayVersion = $reg.DisplayVersion }
            elseif ($reg.ReleaseId) { $displayVersion = $reg.ReleaseId }
        }
        catch {}

        $ver = "$marketing $displayVersion (Build $build)".Trim()
        return $ver
    }
    catch {
        Write-Log -Level "WARNING" -Module "SystemInfo" -Operation "GetWindowsVersion" -Status "FAILED" -Message $_.Exception.Message
        return "Неизвестно"
    }
}

function Get-CPUInfo {
    try {
        $cpus = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)
        $cpu = $cpus[0]

        $load = ($cpus | Measure-Object -Property LoadPercentage -Average).Average
        if ($null -eq $load) { $load = 0 }

        $cores = ($cpus | Measure-Object -Property NumberOfCores -Sum).Sum
        $threads = ($cpus | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum

        return @{
            Model         = if ($cpu.Name) { $cpu.Name.Trim() } else { "Неизвестно" }
            Cores         = if ($cores) { $cores } else { 0 }
            Threads       = if ($threads) { $threads } else { 0 }
            MaxClockSpeed = "$([math]::Round($cpu.MaxClockSpeed / 1000, 2)) GHz"
            CurrentLoad   = [math]::Round($load, 1)
        }
    }
    catch {
        Write-Log -Level "WARNING" -Module "SystemInfo" -Operation "GetCPUInfo" -Status "FAILED" -Message $_.Exception.Message
        return @{ Model = "Неизвестно"; Cores = 0; Threads = 0; MaxClockSpeed = "Неизвестно"; CurrentLoad = 0 }
    }
}

function Get-RAMInfo {
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop

        # TotalVisibleMemorySize / FreePhysicalMemory в КБ
        $totalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
        $freeGB  = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
        $usedGB  = [math]::Round($totalGB - $freeGB, 2)
        $percent = if ($totalGB -gt 0) { [math]::Round(($usedGB / $totalGB) * 100, 1) } else { 0 }

        return @{
            TotalGB      = $totalGB
            FreeGB       = $freeGB
            UsedGB       = $usedGB
            UsagePercent = $percent
        }
    }
    catch {
        Write-Log -Level "WARNING" -Module "SystemInfo" -Operation "GetRAMInfo" -Status "FAILED" -Message $_.Exception.Message
        return @{ TotalGB = 0; FreeGB = 0; UsedGB = 0; UsagePercent = 0 }
    }
}

function Get-GPUInfo {
    <#
    .SYNOPSIS
        Все видеокарты. AdapterRAM (uint32) переполняется на >4ГБ - добираем из реестра
    #>

    try {
        $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
        $gpuList = @()

        # Кэш VRAM из реестра драйвера (qwMemorySize - 64 бита)
        $vramCache = @{}
        try {
            $classPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
            if (Test-Path $classPath) {
                Get-ChildItem -Path $classPath -ErrorAction SilentlyContinue | ForEach-Object {
                    try {
                        $props = Get-ItemProperty -Path $_.PSPath -ErrorAction Stop
                        if ($props.DriverDesc -and $props.'HardwareInformation.qwMemorySize') {
                            $vramCache[$props.DriverDesc] = [long]$props.'HardwareInformation.qwMemorySize'
                        }
                    }
                    catch {}
                }
            }
        }
        catch {}

        foreach ($gpu in $gpus) {
            $name = if ($gpu.Name) { $gpu.Name } else { "Неизвестная видеокарта" }

            $vendor = "Неизвестно"
            if     ($name -match "NVIDIA|GeForce|Quadro|RTX|GTX") { $vendor = "NVIDIA" }
            elseif ($name -match "AMD|Radeon|ATI ")               { $vendor = "AMD" }
            elseif ($name -match "Intel|Arc ")                    { $vendor = "Intel" }
            elseif ($gpu.AdapterCompatibility) {
                if     ($gpu.AdapterCompatibility -match "NVIDIA") { $vendor = "NVIDIA" }
                elseif ($gpu.AdapterCompatibility -match "AMD|ATI") { $vendor = "AMD" }
                elseif ($gpu.AdapterCompatibility -match "Intel")  { $vendor = "Intel" }
            }

            # VRAM: сначала реестр (точнее), потом WMI
            $vramGB = "Неизвестно"
            if ($vramCache.ContainsKey($name) -and $vramCache[$name] -gt 0) {
                $vramGB = [math]::Round($vramCache[$name] / 1GB, 2)
            }
            elseif ($gpu.AdapterRAM -and $gpu.AdapterRAM -gt 0) {
                $vramGB = [math]::Round($gpu.AdapterRAM / 1GB, 2)
            }

            $gpuList += @{
                Name          = $name
                Vendor        = $vendor
                DriverVersion = if ($gpu.DriverVersion) { $gpu.DriverVersion } else { "Неизвестно" }
                AdapterRAM    = $vramGB
                Status        = if ($gpu.Status) { $gpu.Status } else { "Unknown" }
                PNPDeviceID   = $gpu.PNPDeviceID
            }
        }

        return $gpuList
    }
    catch {
        Write-Log -Level "WARNING" -Module "SystemInfo" -Operation "GetGPUInfo" -Status "FAILED" -Message $_.Exception.Message
        return @()
    }
}

function Get-StorageInfo {
    <#
    .SYNOPSIS
        Физические диски + логические тома в одном массиве.
        Том отличается наличием ключа DriveLetter
    #>

    $storageList = @()

    # Физические накопители
    try {
        $physical = @(Get-PhysicalDisk -ErrorAction Stop)
        foreach ($disk in $physical) {
            $storageList += @{
                Model         = if ($disk.FriendlyName) { $disk.FriendlyName } else { "Диск $($disk.DeviceId)" }
                Size          = [math]::Round($disk.Size / 1GB, 2)
                MediaType     = $disk.MediaType.ToString()
                BusType       = $disk.BusType.ToString()
                HealthStatus  = [string]$disk.HealthStatus
                InterfaceType = $disk.BusType.ToString()
                Status        = [string]$disk.HealthStatus
            }
        }
    }
    catch {
        # Fallback на WMI, если Storage-модуль недоступен
        try {
            $disks = @(Get-CimInstance -ClassName Win32_DiskDrive -ErrorAction Stop)
            foreach ($disk in $disks) {
                $storageList += @{
                    Model         = $disk.Model
                    Size          = [math]::Round($disk.Size / 1GB, 2)
                    MediaType     = "Неизвестно"
                    BusType       = $disk.InterfaceType
                    HealthStatus  = $disk.Status
                    InterfaceType = $disk.InterfaceType
                    Status        = $disk.Status
                }
            }
        }
        catch {
            Write-Log -Level "WARNING" -Module "SystemInfo" -Operation "GetPhysicalDisks" -Status "FAILED" -Message $_.Exception.Message
        }
    }

    # Логические тома
    try {
        $volumes = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction Stop)
        foreach ($volume in $volumes) {
            $sizeGB = [math]::Round($volume.Size / 1GB, 2)
            $freeGB = [math]::Round($volume.FreeSpace / 1GB, 2)
            $usedPercent = if ($volume.Size -gt 0) {
                [math]::Round((($volume.Size - $volume.FreeSpace) / $volume.Size) * 100, 1)
            } else { 0 }

            $storageList += @{
                DriveLetter  = $volume.DeviceID
                FreeSpaceGB  = $freeGB
                TotalSizeGB  = $sizeGB
                UsedPercent  = $usedPercent
                FileSystem   = $volume.FileSystem
            }
        }
    }
    catch {
        Write-Log -Level "WARNING" -Module "SystemInfo" -Operation "GetVolumes" -Status "FAILED" -Message $_.Exception.Message
    }

    return $storageList
}

function Get-MotherboardInfo {
    try {
        $baseboard = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop
        return @{
            Manufacturer = if ($baseboard.Manufacturer) { $baseboard.Manufacturer } else { "Неизвестно" }
            Product      = if ($baseboard.Product) { $baseboard.Product } else { "Неизвестно" }
            SerialNumber = if ($baseboard.SerialNumber) { $baseboard.SerialNumber } else { "Неизвестно" }
        }
    }
    catch {
        return @{ Manufacturer = "Неизвестно"; Product = "Неизвестно"; SerialNumber = "Неизвестно" }
    }
}

function Get-DeviceType {
    <#
    .SYNOPSIS
        Ноутбук / ПК. Battery + ChassisTypes
    #>

    try {
        $battery = Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue
        if ($battery) { return "Ноутбук" }

        $enclosure = Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction SilentlyContinue
        if ($enclosure) {
            # 8,9,10,11,12,14,18,21,30,31,32 - мобильные форм-факторы
            $mobileTypes = @(8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32)
            foreach ($type in @($enclosure.ChassisTypes)) {
                if ($mobileTypes -contains [int]$type) { return "Ноутбук" }
            }
            return "Стационарный ПК"
        }

        return "Неизвестно"
    }
    catch {
        return "Неизвестно"
    }
}

function Get-CurrentPowerPlan {
    try {
        $raw = (powercfg /getactivescheme) -join " "
        if ([string]::IsNullOrWhiteSpace($raw) -or $LASTEXITCODE -ne 0) { return "Неизвестно" }
        return $raw.Trim()
    }
    catch {
        return "Неизвестно"
    }
}

function Show-SystemDiagnostics {
    <#
    .SYNOPSIS
        Пункт 13 главного меню - полный отчёт по железу
    #>

    # Пересобираем данные, чтобы показать актуальные значения
    $info = Get-SystemInfo

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║                    ДИАГНОСТИКА СИСТЕМЫ                         ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Write-Host "`n[Windows]" -ForegroundColor Yellow
    Write-Host "  Версия: $($info.WindowsVersion)" -ForegroundColor White

    Write-Host "`n[Процессор]" -ForegroundColor Yellow
    Write-Host "  Модель:           $($info.CPUInfo.Model)" -ForegroundColor White
    Write-Host "  Ядра/Потоки:      $($info.CPUInfo.Cores)/$($info.CPUInfo.Threads)" -ForegroundColor White
    Write-Host "  Макс. частота:    $($info.CPUInfo.MaxClockSpeed)" -ForegroundColor White
    Write-Host "  Текущая загрузка: $($info.CPUInfo.CurrentLoad)%" -ForegroundColor White

    Write-Host "`n[Оперативная память]" -ForegroundColor Yellow
    Write-Host "  Всего:        $($info.RAMInfo.TotalGB) ГБ" -ForegroundColor White
    Write-Host "  Используется: $($info.RAMInfo.UsedGB) ГБ ($($info.RAMInfo.UsagePercent)%)" -ForegroundColor White
    Write-Host "  Свободно:     $($info.RAMInfo.FreeGB) ГБ" -ForegroundColor White

    Write-Host "`n[Видеокарты]" -ForegroundColor Yellow
    if (-not $info.GPUs -or $info.GPUs.Count -eq 0) {
        Write-Host "  Видеокарты не обнаружены или нет доступа к WMI" -ForegroundColor Gray
    }
    else {
        Write-Host "  Обнаружено адаптеров: $($info.GPUs.Count)" -ForegroundColor Cyan
        $n = 1
        foreach ($gpu in $info.GPUs) {
            Write-Host "  --- GPU #$n ---" -ForegroundColor Cyan
            Write-Host "  Модель:         $($gpu.Name)" -ForegroundColor White
            Write-Host "  Производитель:  $($gpu.Vendor)" -ForegroundColor White
            Write-Host "  Драйвер:        $($gpu.DriverVersion)" -ForegroundColor White
            Write-Host "  Память:         $($gpu.AdapterRAM) ГБ" -ForegroundColor White
            Write-Host "  Статус:         $($gpu.Status)" -ForegroundColor White
            $n++
        }
        if ($info.GPUs.Count -gt 1) {
            Write-Host "`n  [INFO] Гибридная графика. Активный адаптер зависит от приложения -" -ForegroundColor Yellow
            Write-Host "         программа не считает первую карту активной автоматически." -ForegroundColor Yellow
        }
    }

    Write-Host "`n[Накопители]" -ForegroundColor Yellow
    $physical = @($info.Storage | Where-Object { -not $_.DriveLetter })
    $volumes  = @($info.Storage | Where-Object { $_.DriveLetter })

    if ($physical.Count -eq 0) {
        Write-Host "  Физические диски: данные недоступны" -ForegroundColor Gray
    }
    else {
        foreach ($disk in $physical) {
            Write-Host "  $($disk.Model)" -ForegroundColor White
            Write-Host "    Размер: $($disk.Size) ГБ | Тип: $($disk.MediaType) | Шина: $($disk.BusType) | Здоровье: $($disk.HealthStatus)" -ForegroundColor Gray
        }
    }

    if ($volumes.Count -gt 0) {
        Write-Host ""
        foreach ($v in $volumes) {
            $color = if ($v.UsedPercent -gt 90) { "Red" } elseif ($v.UsedPercent -gt 75) { "Yellow" } else { "Green" }
            Write-Host "  Диск $($v.DriveLetter) : $($v.FreeSpaceGB) ГБ свободно из $($v.TotalSizeGB) ГБ ($($v.UsedPercent)% занято)" -ForegroundColor $color
        }
    }

    Write-Host "`n[Материнская плата]" -ForegroundColor Yellow
    Write-Host "  Производитель: $($info.Motherboard.Manufacturer)" -ForegroundColor White
    Write-Host "  Модель:        $($info.Motherboard.Product)" -ForegroundColor White

    Write-Host "`n[Тип устройства]" -ForegroundColor Yellow
    Write-Host "  $($info.DeviceType)" -ForegroundColor White

    Write-Host "`n[Схема электропитания]" -ForegroundColor Yellow
    Write-Host "  $($info.PowerPlan)" -ForegroundColor White

    Write-Host "`n[Права администратора]" -ForegroundColor Yellow
    if ($script:IsAdmin) {
        Write-Host "  ДА - доступны все операции" -ForegroundColor Green
    }
    else {
        Write-Host "  НЕТ - системные изменения недоступны, диагностика работает" -ForegroundColor Yellow
    }

    Write-Log -Level "INFO" -Module "SystemInfo" -Operation "ShowDiagnostics" -Status "SUCCESS" -Message "Отчёт показан"

    Write-Host "`nНажмите любую клавишу для возврата в меню..." -ForegroundColor Gray
    try { $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown") } catch {}
}

