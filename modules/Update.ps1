<#
.SYNOPSIS
    Модуль обновлений программы
.DESCRIPTION
    Проверка манифеста по HTTPS, обязательная проверка SHA256, защита от Zip Slip,
    проверка состава пакета, бэкап текущей версии, установка только с подтверждением.
    Без настроенного сервера обновление не выполняется.
#>

$script:UpdateAllowedPrefix = @("modules/", "tests/")
$script:UpdateAllowedRootFile = @("Start.bat", "Optimizer.ps1", "README.md", "CHANGELOG.md")
$script:UpdateMaxPackageMB = 100

function Test-WuoUpdateConfig {
    if (-not $script:Config -or [string]::IsNullOrWhiteSpace($script:Config.updateServer)) {
        Write-Host "`n[INFO] Сервер обновлений не настроен" -ForegroundColor Yellow
        Write-Host "Укажите адрес в config/settings.json, поле updateServer, либо через пункт 18 -> Настройки." -ForegroundColor Gray
        Write-Host "Требования: только HTTPS, доверенный сервер, манифест version.json с полем sha256." -ForegroundColor Gray
        Write-Host "Программа не использует выдуманные адреса и не качает код из непроверенных источников." -ForegroundColor Gray
        return $null
    }

    $url = [string]$script:Config.updateServer
    $uri = $null
    if (-not [System.Uri]::TryCreate($url, [System.UriKind]::Absolute, [ref]$uri)) {
        Write-Host "`n[ОШИБКА] Некорректный адрес сервера: $url" -ForegroundColor Red
        return $null
    }
    if ($uri.Scheme -ne "https") {
        Write-Host "`n[ОШИБКА] Разрешён только HTTPS. Указано: $($uri.Scheme)" -ForegroundColor Red
        return $null
    }

    return $uri
}

function Get-WuoUpdateManifest {
    param([Parameter(Mandatory=$true)][System.Uri]$BaseUri)

    $manifestUrl = "{0}://{1}{2}/version.json" -f $BaseUri.Scheme, $BaseUri.Authority, $BaseUri.AbsolutePath.TrimEnd('/')

    Write-Host "`n[INFO] Запрос манифеста: $manifestUrl" -ForegroundColor Gray

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

        # Редиректы манифеста проверяем вручную: Invoke-RestMethod в PS 5.1
        # следует им молча и может прийти с постороннего хоста или по http
        $uri = [System.Uri]$manifestUrl
        $response = $null
        $m = $null
        try {
            for ($hop = 0; $hop -le 5; $hop++) {
                if ($uri.Scheme -ne 'https' -or $uri.Authority -ne $BaseUri.Authority -or $uri.UserInfo) {
                    throw "Недопустимый адрес манифеста: $uri"
                }
                $request = [System.Net.HttpWebRequest]::Create($uri)
                $request.Method = 'GET'
                $request.Timeout = 20000
                $request.AllowAutoRedirect = $false
                $response = $request.GetResponse()
                $code = [int]$response.StatusCode
                if ($code -ge 300 -and $code -lt 400) {
                    $location = [string]$response.Headers['Location']
                    $response.Dispose(); $response = $null
                    if ([string]::IsNullOrWhiteSpace($location)) { throw "Редирект без адреса (код $code)" }
                    $uri = [System.Uri]::new($uri, $location)
                    continue
                }
                if ($code -lt 200 -or $code -ge 300) { throw "Сервер вернул код $code" }
                break
            }
            if (-not $response) { throw "Слишком много редиректов" }
            $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
            try { $json = $reader.ReadToEnd() }
            finally { $reader.Dispose() }
            $m = $json | ConvertFrom-Json -ErrorAction Stop
        }
        finally { if ($response) { $response.Dispose() } }
    }
    catch {
        Write-Host "[ОШИБКА] Манифест недоступен: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "[INFO] Проверьте подключение, адрес сервера и доступность version.json" -ForegroundColor Yellow
        return $null
    }

    foreach ($field in @("version", "url", "sha256")) {
        if (($m.PSObject.Properties.Name -notcontains $field) -or [string]::IsNullOrWhiteSpace([string]$m.$field)) {
            Write-Host "[ОШИБКА] В манифесте отсутствует обязательное поле: $field" -ForegroundColor Red
            Write-Host "[INFO] Без sha256 установка невозможна - проверка подлинности обязательна" -ForegroundColor Yellow
            return $null
        }
    }

    $pkgUri = $null
    if (-not [System.Uri]::TryCreate([string]$m.url, [System.UriKind]::Absolute, [ref]$pkgUri)) {
        Write-Host "[ОШИБКА] Некорректный url пакета в манифесте" -ForegroundColor Red
        return $null
    }
    if ($pkgUri.Scheme -ne "https") {
        Write-Host "[ОШИБКА] Пакет должен загружаться по HTTPS" -ForegroundColor Red
        return $null
    }
    if ($pkgUri.Authority -ne $BaseUri.Authority) {
        Write-Host "[ОШИБКА] Пакет на другом хосте ($($pkgUri.Authority)), ожидался $($BaseUri.Authority)" -ForegroundColor Red
        Write-Host "[INFO] Загрузка с посторонних хостов запрещена" -ForegroundColor Yellow
        return $null
    }
    if ([System.IO.Path]::GetExtension($pkgUri.AbsolutePath).ToLower() -ne ".zip") {
        Write-Host "[ОШИБКА] Поддерживаются только пакеты .zip" -ForegroundColor Red
        return $null
    }

    $hash = ([string]$m.sha256).Trim().ToLower()
    if ($hash -notmatch '^[0-9a-f]{64}$') {
        Write-Host "[ОШИБКА] Поле sha256 не похоже на SHA256-хэш (ожидается 64 hex-символа)" -ForegroundColor Red
        return $null
    }

    $size = [long]0
    if ($m.PSObject.Properties.Name -contains 'size' -and $m.size) {
        if (-not [long]::TryParse([string]$m.size, [ref]$size)) { $size = 0 }
    }

    return @{
        Version   = [string]$m.version
        PackageUri = $pkgUri
        Sha256    = $hash
        Changelog = if ($m.PSObject.Properties.Name -contains "changelog") { [string]$m.changelog } else { "(список изменений не указан)" }
        SizeBytes = $size
    }
}

function Compare-WuoVersion {
    <#
    .SYNOPSIS
        Сравнение версий по числовым компонентам. Возвращает -1/0/1 или $null,
        если сравнить версии нельзя (тогда обновление НЕ предлагается)
    #>
    param([string]$Remote, [string]$Local)

    function ConvertTo-WuoVersionParts {
        param([string]$Text)
        $s = [string]$Text
        if ([string]::IsNullOrWhiteSpace($s)) { return $null }
        $s = $s.Trim() -replace '^[vV]', '' -replace '[-+].*$', ''
        $parts = @($s.Split('.'))
        if ($parts.Count -eq 0) { return $null }
        $numbers = @()
        foreach ($p in $parts) {
            $n = 0
            if (-not [int]::TryParse($p, [ref]$n) -or $n -lt 0) { return $null }
            $numbers += $n
        }
        return ,$numbers
    }

    $r = ConvertTo-WuoVersionParts $Remote
    $l = ConvertTo-WuoVersionParts $Local
    if (-not $r -or -not $l) { return $null }

    $count = [math]::Max($r.Count, $l.Count)
    for ($i = 0; $i -lt $count; $i++) {
        $rv = if ($i -lt $r.Count) { $r[$i] } else { 0 }
        $lv = if ($i -lt $l.Count) { $l[$i] } else { 0 }
        if ($rv -gt $lv) { return 1 }
        if ($rv -lt $lv) { return -1 }
    }
    return 0
}

function Get-WuoUpdatePackage {
    param([Parameter(Mandatory=$true)][hashtable]$Manifest, [Parameter(Mandatory=$true)][string]$StagePath)

    $pkgPath = Join-Path $StagePath "package.zip"

    Write-Host "`n[INFO] Загрузка пакета..." -ForegroundColor Cyan
    Write-Host "  $($Manifest.PackageUri.AbsoluteUri)" -ForegroundColor Gray

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

        # Редиректы обрабатываем сами: автоматический переход мог бы увести
        # загрузку на другой хост или на http в обход проверок манифеста
        $uri = $Manifest.PackageUri
        $response = $null
        for ($hop = 0; $hop -le 5; $hop++) {
            if ($uri.Scheme -ne 'https' -or $uri.UserInfo) {
                throw "Редирект на небезопасный адрес: $uri"
            }
            if ($uri.Authority -ne $Manifest.PackageUri.Authority) {
                throw "Редирект на посторонний хост: $($uri.Authority)"
            }

            $request = [System.Net.HttpWebRequest]::Create($uri)
            $request.Method = "GET"
            $request.Timeout = 60000
            $request.ReadWriteTimeout = 60000
            $request.AllowAutoRedirect = $false

            $response = $request.GetResponse()
            $code = [int]$response.StatusCode

            if ($code -ge 300 -and $code -lt 400) {
                $location = [string]$response.Headers['Location']
                $response.Dispose()
                $response = $null
                if ([string]::IsNullOrWhiteSpace($location)) {
                    throw "Сервер вернул редирект без адреса (код $code)"
                }
                $uri = [System.Uri]::new($uri, $location)
                continue
            }

            break
        }

        if (-not $response) { throw "Слишком много редиректов при загрузке пакета" }
        $finalCode = [int]$response.StatusCode
        if ($finalCode -lt 200 -or $finalCode -ge 300) { throw "Сервер вернул код $finalCode" }

        try {
            $length = $response.ContentLength
            if ($length -gt ($script:UpdateMaxPackageMB * 1MB)) {
                throw "Пакет больше лимита $($script:UpdateMaxPackageMB) МБ"
            }

            $inStream = $response.GetResponseStream()
            $outStream = [System.IO.File]::Create($pkgPath)
            try {
                $buffer = New-Object byte[] 65536
                $total = [long]0
                while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $outStream.Write($buffer, 0, $read)
                    $total += $read
                    if ($total -gt ($script:UpdateMaxPackageMB * 1MB)) { throw "Превышен лимит размера при загрузке" }
                }
            }
            finally {
                $outStream.Dispose()
                $inStream.Dispose()
            }
        }
        finally { $response.Dispose() }
    }
    catch {
        Write-Host "[ОШИБКА] Загрузка не удалась: $($_.Exception.Message)" -ForegroundColor Red
        if (Test-Path $pkgPath) { Remove-Item $pkgPath -Force -ErrorAction SilentlyContinue }
        return $null
    }

    Write-Host "[INFO] Проверка SHA256..." -ForegroundColor Cyan
    try {
        $actual = (Get-FileHash -Path $pkgPath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLower()
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось вычислить хэш: $_" -ForegroundColor Red
        Remove-Item $pkgPath -Force -ErrorAction SilentlyContinue
        return $null
    }

    if ($actual -ne $Manifest.Sha256) {
        Write-Host "[ОШИБКА] Хэш не совпадает - пакет отклонён" -ForegroundColor Red
        Write-Host "  Ожидалось: $($Manifest.Sha256)" -ForegroundColor Gray
        Write-Host "  Получено:  $actual" -ForegroundColor Gray
        Write-Log -Level "ERROR" -Module "Update" -Operation "VerifyHash" -Status "FAILED" -Message "Ожидался $($Manifest.Sha256), получен $actual"
        Remove-Item $pkgPath -Force -ErrorAction SilentlyContinue
        return $null
    }

    Write-Host "[OK] Подлинность подтверждена (SHA256 совпал)" -ForegroundColor Green
    Write-Log -Level "SUCCESS" -Module "Update" -Operation "VerifyHash" -Status "SUCCESS" -Message $actual
    return $pkgPath
}

function Expand-WuoUpdatePackage {
    <#
    .SYNOPSIS
        Распаковка с проверкой каждого пути: Zip Slip, абсолютные пути, недопустимые файлы
    #>

    param([Parameter(Mandatory=$true)][string]$PackagePath, [Parameter(Mandatory=$true)][string]$StagePath)

    $extractPath = Join-Path $StagePath "files"
    New-Item -ItemType Directory -Path $extractPath -Force | Out-Null
    $extractRoot = [System.IO.Path]::GetFullPath($extractPath)

    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop

    $zip = $null
    $accepted = @()

    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)

        foreach ($entry in $zip.Entries) {
            $rel = $entry.FullName -replace '\\', '/'

            if ([string]::IsNullOrWhiteSpace($rel)) { continue }

            # Записи каталогов в zip заканчиваются на '/' и не содержат файла.
            # Раньше они попадали в проверку и роняли распаковку целиком.
            if ($rel.EndsWith('/') -or [string]::IsNullOrEmpty($entry.Name)) { continue }

            # Запрет абсолютных путей и выхода за пределы каталога
            if ($rel.StartsWith("/") -or $rel -match '^[a-zA-Z]:' -or ($rel -split '/') -contains '..') {
                throw "Недопустимый путь в архиве: $rel"
            }

            $isRootFile = ($script:UpdateAllowedRootFile -contains $rel)
            $isAllowedDir = $false
            foreach ($prefix in $script:UpdateAllowedPrefix) {
                if ($rel.StartsWith($prefix) -and $rel.ToLower().EndsWith(".ps1")) { $isAllowedDir = $true; break }
            }

            if (-not ($isRootFile -or $isAllowedDir)) {
                throw "Файл вне разрешённого списка: $rel (обновление меняет только скрипты программы)"
            }

            $targetPath = [System.IO.Path]::GetFullPath((Join-Path $extractRoot ($rel -replace '/', '\')))
            if (-not $targetPath.StartsWith($extractRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Путь выходит за пределы каталога распаковки: $rel"
            }

            $targetDir = Split-Path $targetPath -Parent
            if (-not (Test-Path $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }

            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $targetPath, $true)
            $accepted += $rel
        }
    }
    catch {
        Write-Host "[ОШИБКА] Пакет отклонён: $($_.Exception.Message)" -ForegroundColor Red
        Write-Log -Level "ERROR" -Module "Update" -Operation "ExtractPackage" -Status "FAILED" -Message $_.Exception.Message
        return $null
    }
    finally {
        if ($zip) { $zip.Dispose() }
    }

    if ($accepted.Count -eq 0) {
        Write-Host "[ОШИБКА] В пакете нет допустимых файлов" -ForegroundColor Red
        return $null
    }

    # Оптимизатор не должен обновляться сам на ходу - главный файл трогаем только с подтверждением
    Write-Host "[OK] Проверено и распаковано файлов: $($accepted.Count)" -ForegroundColor Green
    return @{ Path = $extractRoot; Files = $accepted }
}

function Install-WuoUpdate {
    param([Parameter(Mandatory=$true)][hashtable]$Extracted, [Parameter(Mandatory=$true)][string]$NewVersion)

    Write-Host "`n[INFO] Подготовка установки версии $NewVersion" -ForegroundColor Cyan

    $files = @($Extracted.Files)
    $touchesMain = ($files -contains "Optimizer.ps1" -or $files -contains "Start.bat")

    Write-Host "`nБудут обновлены файлы:" -ForegroundColor Yellow
    foreach ($f in $files) { Write-Host "  - $f" -ForegroundColor White }

    Write-Host "`nНе затрагиваются: config/, backups/, logs/, reports/" -ForegroundColor Cyan
    if ($touchesMain) {
        Write-Host "[WARNING] Обновляется главный файл. После установки программу нужно перезапустить" -ForegroundColor Yellow
    }

    if (Test-WuoDryRun) { return }

    $confirm = Confirm-WuoDangerousAction -Prompt "`nУстановить обновление? (y/n)"
    if (-not $confirm) {
        Write-Host "[ОТМЕНА] Установка не выполнена" -ForegroundColor Yellow
        return
    }

    # Бэкап текущих версий только тех файлов, которые будут заменены
    $backupDir = Join-Path $script:BackupsPath ("version_{0}" -f (Get-Date -Format "yyyyMMdd_HHmmss"))
    try {
        New-Item -ItemType Directory -Path $backupDir -Force -ErrorAction Stop | Out-Null
        foreach ($f in $files) {
            $src = Join-Path $script:RootPath ($f -replace '/', '\')
            if (Test-Path -LiteralPath $src) {
                $dst = Join-Path $backupDir ($f -replace '/', '\')
                $dstDir = Split-Path $dst -Parent
                if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
                Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
            }
        }
        Write-Host "[OK] Бэкап текущей версии: $backupDir" -ForegroundColor Green
    }
    catch {
        Write-Host "[ОШИБКА] Бэкап не создан - установка отменена: $_" -ForegroundColor Red
        return
    }

    $ok = 0; $failed = 0
    foreach ($f in $files) {
        $src = Join-Path $Extracted.Path ($f -replace '/', '\')
        $dst = Join-Path $script:RootPath ($f -replace '/', '\')
        try {
            $dstDir = Split-Path $dst -Parent
            if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
            Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
            $ok++
        }
        catch {
            $failed++
            Write-Host "[ОШИБКА] $f : $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    $status = if ($failed -gt 0) { "PARTIAL" } else { "SUCCESS" }
    $color = if ($failed -gt 0) { "Yellow" } else { "Green" }
    Write-Host "`n[$status] Обновлено файлов: $ok | Ошибок: $failed" -ForegroundColor $color
    Write-Log -Level $(if ($failed -gt 0) { "WARNING" } else { "SUCCESS" }) -Module "Update" -Operation "Install" -Status $status -Message "Версия $NewVersion, файлов $ok, ошибок $failed"

    if ($failed -gt 0) {
        Write-Host "[WARNING] Часть файлов не обновлена. Откат: скопируйте файлы из $backupDir" -ForegroundColor Yellow
    }

    Write-Host "`n[INFO] Перезапустите Start.bat, чтобы загрузить новый код" -ForegroundColor Yellow
    Write-Host "[INFO] Автоматический перезапуск не выполняется" -ForegroundColor Yellow
}

function Invoke-UpdateCheck {
    <#
    .SYNOPSIS
        Пункт 17 главного меню
    #>

    Write-Host "`n╔════════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "║         ПРОВЕРКА ОБНОВЛЕНИЙ                                    ║" -ForegroundColor Cyan
    Write-Host "╚════════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan

    Write-Host "`nТекущая версия: $($script:Version)" -ForegroundColor White

    $baseUri = Test-WuoUpdateConfig
    if (-not $baseUri) { return }

    $manifest = Get-WuoUpdateManifest -BaseUri $baseUri
    if (-not $manifest) { return }

    Write-Host "`nВерсия на сервере: $($manifest.Version)" -ForegroundColor White

    $cmp = Compare-WuoVersion -Remote $manifest.Version -Local $script:Version
    if ($null -eq $cmp) {
        Write-Host "[WARNING] Не удалось сравнить версии ('$($manifest.Version)' и '$($script:Version)') - обновление не предлагается" -ForegroundColor Yellow
        Write-Log -Level "WARNING" -Module "Update" -Operation "Check" -Status "FAILED" -Message "Не удалось сравнить версии"
        return
    }
    if ($cmp -le 0) {
        Write-Host "[OK] Установлена актуальная версия" -ForegroundColor Green
        Write-Log -Level "INFO" -Module "Update" -Operation "Check" -Status "SUCCESS" -Message "Актуальна: $($script:Version)"
        return
    }

    Write-Host "`n[Доступно обновление]" -ForegroundColor Green
    Write-Host $manifest.Changelog -ForegroundColor White

    Write-Host "`n  1. Скачать и проверить (без установки)" -ForegroundColor White
    Write-Host "  2. Скачать, проверить и установить" -ForegroundColor White
    Write-Host "  0. Отказаться" -ForegroundColor Gray

    $choice = Read-Host "`nВыбор"
    if ($choice -notin @("1", "2")) {
        Write-Host "[ОТМЕНА] Обновление не выполняется" -ForegroundColor Yellow
        return
    }

    $stagePath = Join-Path $env:TEMP ("WuoUpdate_{0}" -f (Get-Date -Format "yyyyMMdd_HHmmss"))
    try {
        New-Item -ItemType Directory -Path $stagePath -Force -ErrorAction Stop | Out-Null
    }
    catch {
        Write-Host "[ОШИБКА] Не удалось создать временный каталог: $_" -ForegroundColor Red
        return
    }

    try {
        $pkg = Get-WuoUpdatePackage -Manifest $manifest -StagePath $stagePath
        if (-not $pkg) { return }

        if ($choice -eq "1") {
            Write-Host "`n[OK] Пакет загружен и проверен: $pkg" -ForegroundColor Green
            Write-Host "[INFO] Установка не выполнялась" -ForegroundColor Yellow
            return
        }

        $extracted = Expand-WuoUpdatePackage -PackagePath $pkg -StagePath $stagePath
        if (-not $extracted) { return }

        Install-WuoUpdate -Extracted $extracted -NewVersion $manifest.Version
    }
    finally {
        # Временные файлы убираем, кроме случая ручного скачивания
        if ($choice -ne "1" -and (Test-Path $stagePath)) {
            Remove-Item -LiteralPath $stagePath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
