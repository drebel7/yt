#requires -Version 5.1
<#
    konwertuj-mini2.ps1 - zleca konwersje plikow na mini2 przez udzial sieciowy.

    Uzycie:
        .\konwertuj-mini2.ps1 -Path 'C:\...\_doKonwersji'
        .\konwertuj-mini2.ps1 -Path 'film.mkv'
        .\konwertuj-mini2.ps1 -Path 'C:\...\_doKonwersji' -DryRun

    Parametry:
        -Path              plik albo katalog (przetwarzany rekurencyjnie)
        -ShareRoot         korzen kolejki na udziale (domyslnie V:\_konwersja)
        -DryRun            tylko pokaz plan, nic nie kopiuje
        -KeepRemoteJob     nie usuwaj katalogu joba z V: po udanym odbiorze
        -PollSeconds       odstep odpytywania statusu (domyslnie 10 s)
        -TimeoutMinutes    limit konwersji po stronie mini2 (domyslnie 180)
        -Crf/-Preset/-Level/-MaxHeight  parametry konwersji (jak w kodeki.ps1)
        -Force             nadpisz istniejacy plik docelowy
        -LogPath           opcjonalny CSV z podsumowaniem

    Zasady:
        - pliki zgodne z profilem starego TV sa pomijane,
        - oryginaly na laptopie nigdy nie sa modyfikowane ani usuwane,
        - wynik trafia obok oryginalu (nazwa z sufiksem ustawien z kodeki.ps1),
        - kazdy plik jest weryfikowany SHA256 i Test-OldTvProfile po odbiorze.
#>

param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Path,

    [string]$ShareRoot = 'V:\_konwersja',
    [switch]$DryRun,
    [switch]$KeepRemoteJob,
    [int]$PollSeconds = 10,
    [int]$TimeoutMinutes = 180,
    [int]$Crf = 21,
    [string]$Preset = 'slow',
    [string]$Level = '4.0',
    [int]$MaxHeight = 720,
    [switch]$Force,
    [string]$LogPath
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$kodekiFn = Join-Path $root 'kodeki.ps1'
if (-not (Test-Path -LiteralPath $kodekiFn)) { throw "Nie znaleziono: $kodekiFn" }
. $kodekiFn

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Get-Sha256Hex {
    param([Parameter(Mandatory = $true)][string]$FilePath)
    return (Get-FileHash -LiteralPath $FilePath -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-StringSha256Hex {
    param([Parameter(Mandatory = $true)][string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
    }
    finally { $sha.Dispose() }
}

function Write-JsonAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)]$Object
    )
    $dir = Split-Path -Parent $FilePath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $tmp = $FilePath + '.tmp'
    [System.IO.File]::WriteAllText($tmp, ($Object | ConvertTo-Json -Depth 8), $utf8NoBom)
    if (Test-Path -LiteralPath $FilePath) { Remove-Item -LiteralPath $FilePath -Force }
    Move-Item -LiteralPath $tmp -Destination $FilePath
}

function Read-JsonFile {
    param([Parameter(Mandatory = $true)][string]$FilePath)
    return (Get-Content -LiteralPath $FilePath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Get-FreeBytes {
    param([Parameter(Mandatory = $true)][string]$PathOnShare)
    try {
        $dirInfo = New-Object System.IO.DirectoryInfo($PathOnShare)
        $drive = $dirInfo.Root
        if ($drive -and $drive.Name) {
            $di = New-Object System.IO.DriveInfo($drive.Name)
            if ($di.IsReady) { return [int64]$di.AvailableFreeSpace }
        }
    }
    catch { }
    return $null
}

function Get-JobId {
    param([System.IO.FileInfo]$File, [string]$SettingsKey)
    $base = [System.IO.Path]::GetFileNameWithoutExtension($File.Name)
    $safe = ($base -replace '[^A-Za-z0-9._-]', '_')
    if ($safe.Length -gt 70) { $safe = $safe.Substring(0, 70) }
    $safe = $safe.Trim('_', '.', '-')
    if (-not $safe) { $safe = 'job' }
    $key = ('{0}|{1}|{2}|{3}' -f $File.FullName, $File.Length, $File.LastWriteTimeUtc.Ticks, $SettingsKey)
    $hash = Get-StringSha256Hex -Text $key
    return ('{0}-{1}' -f $safe, $hash.Substring(0, 12))
}

if (-not (Test-Path -LiteralPath $Path)) { throw "Nie znaleziono: $Path" }
$item = Get-Item -LiteralPath $Path

if ($item.PSIsContainer) {
    $files = @(Get-ChildItem -LiteralPath $item.FullName -File -Recurse -Force -ErrorAction SilentlyContinue |
        Where-Object {
            $script:MediaExtensions -contains $_.Extension.ToLowerInvariant() -and
            $_.Name -notmatch '\.orig\.[^.]+$' -and
            $_.Name -notmatch '\.compat\.mp4$' -and
            $_.Name -notmatch '\.part$' -and
            $_.DirectoryName -notmatch '[\\/]\.(archives|staging)([\\/]|$)'
        } | Sort-Object FullName)
}
else {
    $files = @($item)
}

if ($files.Count -eq 0) {
    Write-Host "Brak plikow multimedialnych do sprawdzenia w: $Path"
    return
}

$settingsKey = ('{0}|{1}|{2}|{3}' -f $Crf, $Preset, $Level, $MaxHeight)
$incoming = Join-Path $ShareRoot 'incoming'
$running  = Join-Path $ShareRoot 'running'
$done     = Join-Path $ShareRoot 'done'
$failed   = Join-Path $ShareRoot 'failed'

$results = New-Object System.Collections.Generic.List[object]
$toProcess = New-Object System.Collections.Generic.List[object]

Write-Host "Pre-check profilu starego TV (maxHeight=$MaxHeight)..." -ForegroundColor Cyan
foreach ($file in $files) {
    $check = Test-OldTvProfile -Path $file.FullName -MaxHeight $MaxHeight
    if ($check -and $check.Compatible) {
        Write-Host ("  SKIP  {0}" -f $file.Name) -ForegroundColor DarkGray
        $results.Add([pscustomobject]@{
            Name = $file.Name; Path = $file.FullName; Status = 'SKIP'; Target = ''
            Reason = 'zgodny z profilem'; SizeMB = [math]::Round($file.Length / 1MB, 1); Seconds = 0
        })
        continue
    }
    $why = if ($check) { $check.Issues } else { 'nie mozna odczytac pliku' }
    Write-Host ("  DO KONWERSJI  {0}  ({1})" -f $file.Name, $why) -ForegroundColor Yellow
    $toProcess.Add($file)
}

if ($toProcess.Count -eq 0) {
    Write-Host "Wszystkie pliki sa zgodne - nic do zrobienia." -ForegroundColor Green
    return
}

if ($DryRun) {
    $totalMb = ($toProcess | ForEach-Object { $_.Length / 1MB } | Measure-Object -Sum).Sum
    $est = [math]::Round($totalMb / 20 / 60, 1)
    Write-Host ""
    Write-Host ("DRY-RUN: do przeslania {0} plikow, {1} MB (~{2} min uploadu przy 20 MB/s)." -f $toProcess.Count, [math]::Round($totalMb, 1), $est) -ForegroundColor Cyan
    return
}

if (-not (Test-Path -LiteralPath $ShareRoot)) { throw "Brak udzialu kolejki: $ShareRoot" }
foreach ($d in @($incoming, $running, $done, $failed)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}

$idx = 0
foreach ($file in $toProcess) {
    $idx++
    Write-Host ""
    Write-Host ("[{0}/{1}] {2}" -f $idx, $toProcess.Count, $file.Name) -ForegroundColor Cyan
    try {
        $jobId = Get-JobId -File $file -SettingsKey $settingsKey
        $jobIncoming = Join-Path $incoming $jobId
        $jobRunning  = Join-Path $running $jobId
        $jobDone     = Join-Path $done $jobId
        $jobFailed   = Join-Path $failed $jobId
        $doneStatusPath = Join-Path $jobDone 'status.json'
        $failedStatusPath = Join-Path $jobFailed 'status.json'

        $needUpload = $true
        if (Test-Path -LiteralPath $doneStatusPath) {
            Write-Host "  Job juz gotowy na V: - pomijam upload." -ForegroundColor DarkGray
            $needUpload = $false
        }
        elseif (Test-Path -LiteralPath $jobRunning) {
            Write-Host "  Job juz w trakcie na mini2 - czekam na wynik." -ForegroundColor DarkGray
            $needUpload = $false
        }
        elseif (Test-Path -LiteralPath (Join-Path $jobIncoming 'job.json')) {
            Write-Host "  Job juz w kolejce na V: - czekam na wynik." -ForegroundColor DarkGray
            $needUpload = $false
        }
        elseif (Test-Path -LiteralPath $jobFailed) {
            Write-Host "  Poprzednia proba joba zakonczyla sie bledem - ponawiam." -ForegroundColor Yellow
            Remove-Item -LiteralPath $jobFailed -Recurse -Force -ErrorAction SilentlyContinue
        }
        elseif (Test-Path -LiteralPath $jobIncoming) {
            Remove-Item -LiteralPath $jobIncoming -Recurse -Force -ErrorAction SilentlyContinue
        }

        if ($needUpload) {
            $free = Get-FreeBytes -PathOnShare $ShareRoot
            $needed = [int64]($file.Length * 1.5) + 1GB
            if ($null -ne $free -and $free -lt $needed) {
                throw ("za malo miejsca na V:: wolne {0} MB, potrzeba ~{1} MB" -f [math]::Round($free / 1MB), [math]::Round($needed / 1MB))
            }

            Write-Host ("  Liczenie SHA256 zrodla...") -ForegroundColor DarkGray
            $srcHash = Get-Sha256Hex -FilePath $file.FullName
            $srcSize = $file.Length

            $srcDir = Join-Path $jobIncoming 'source'
            New-Item -ItemType Directory -Force -Path $srcDir | Out-Null
            $remoteSource = Join-Path $srcDir $file.Name
            $partPath = $remoteSource + '.part'
            Write-Host ("  Upload {0} MB..." -f [math]::Round($srcSize / 1MB, 1)) -ForegroundColor Cyan
            Copy-Item -LiteralPath $file.FullName -Destination $partPath -Force
            if (Test-Path -LiteralPath $remoteSource) { Remove-Item -LiteralPath $remoteSource -Force }
            Move-Item -LiteralPath $partPath -Destination $remoteSource

            $jobObj = [pscustomobject]@{
                protocolVersion = 1
                jobId           = $jobId
                createdAt       = (Get-Date).ToString('o')
                sourceName      = $file.Name
                sourceSize      = $srcSize
                sourceSha256    = $srcHash
                options         = [pscustomobject]@{
                    crf            = $Crf
                    preset         = $Preset
                    level          = $Level
                    maxHeight      = $MaxHeight
                    timeoutMinutes = $TimeoutMinutes
                }
            }
            Write-JsonAtomic -FilePath (Join-Path $jobIncoming 'job.json') -Object $jobObj
            Write-Host "  Zlecenie w kolejce." -ForegroundColor DarkGray
        }

        # Czekanie na status done/failed
        $waitStart = Get-Date
        $lastReport = Get-Date
        $status = $null
        $maxWaitSec = ($TimeoutMinutes + 15) * 60
        $reportedSize = -1
        while ($true) {
            if (Test-Path -LiteralPath $doneStatusPath) {
                $status = Read-JsonFile -FilePath $doneStatusPath
                if ($status.state -eq 'done') { break }
            }
            if (Test-Path -LiteralPath $failedStatusPath) {
                $failStatus = Read-JsonFile -FilePath $failedStatusPath
                $r = if ($failStatus -and $failStatus.reason) { $failStatus.reason } else { 'nieznany blad' }
                throw "konwersja na mini2 nieudana: $r"
            }
            $elapsed = (Get-Date) - $waitStart
            if ($elapsed.TotalSeconds -gt $maxWaitSec) {
                throw ("przekroczono czas oczekiwania ({0} min); job zostal na V: {1}" -f $TimeoutMinutes + 15, $jobId)
            }
            if (((Get-Date) - $lastReport).TotalSeconds -ge 60) {
                $progress = ''
                $tmpDir = Join-Path $jobRunning 'source'
                if (Test-Path -LiteralPath $tmpDir) {
                    $tmpFile = @(Get-ChildItem -LiteralPath $tmpDir -Filter '*.compat.mp4' -File -ErrorAction SilentlyContinue | Select-Object -First 1)
                    if ($tmpFile.Count -gt 0) {
                        $sizeMb = [math]::Round($tmpFile[0].Length / 1MB, 1)
                        if ($sizeMb -ne $reportedSize) {
                            $reportedSize = $sizeMb
                            $progress = " (plik roboczy: $sizeMb MB)"
                        }
                    }
                }
                Write-Host ("  ...czekam {0} min{1}" -f [math]::Round($elapsed.TotalMinutes, 1), $progress) -ForegroundColor DarkGray
                $lastReport = Get-Date
            }
            Start-Sleep -Seconds $PollSeconds
        }

        $remoteResult = Join-Path $jobDone ([string]$status.resultName)
        if (-not (Test-Path -LiteralPath $remoteResult)) { throw "brak pliku wyniku na V:: $remoteResult" }
        $remoteSize = (Get-Item -LiteralPath $remoteResult).Length
        if ($null -ne $status.resultSize -and $remoteSize -ne [int64]$status.resultSize) {
            throw ("rozmiar wyniku na V: {0} != {1}" -f $remoteSize, $status.resultSize)
        }

        $destDir = Split-Path -Parent $file.FullName
        $target = Join-Path $destDir ([string]$status.resultName)
        if ((Test-Path -LiteralPath $target) -and -not $Force) {
            $existingCheck = Test-OldTvProfile -Path $target -MaxHeight $MaxHeight
            if ($existingCheck -and $existingCheck.Compatible) {
                Write-Host ("  Plik docelowy juz istnieje i jest zgodny - pomijam: {0}" -f $status.resultName) -ForegroundColor Yellow
                if (-not $KeepRemoteJob) { Remove-Item -LiteralPath $jobDone -Recurse -Force -ErrorAction SilentlyContinue }
                $results.Add([pscustomobject]@{
                    Name = $file.Name; Path = $file.FullName; Status = 'SKIP'; Target = $target
                    Reason = 'plik docelowy juz istnieje'; SizeMB = 0; Seconds = $status.seconds
                })
                continue
            }
            throw "plik docelowy juz istnieje i nie jest zgodny: $target (uzyj -Force aby nadpisac)"
        }

        $localPart = $target + '.part'
        if (Test-Path -LiteralPath $localPart) { Remove-Item -LiteralPath $localPart -Force }
        Write-Host ("  Pobieranie wyniku {0} MB..." -f [math]::Round($remoteSize / 1MB, 1)) -ForegroundColor Cyan
        Copy-Item -LiteralPath $remoteResult -Destination $localPart -Force

        $localHash = Get-Sha256Hex -FilePath $localPart
        if ($status.resultSha256 -and $localHash -ne ([string]$status.resultSha256).ToLowerInvariant()) {
            Remove-Item -LiteralPath $localPart -Force -ErrorAction SilentlyContinue
            throw 'SHA256 pobranego wyniku niezgodny ze statusem mini2'
        }
        $localCheck = Test-OldTvProfile -Path $localPart -MaxHeight $MaxHeight
        if (-not $localCheck -or -not $localCheck.Compatible) {
            $why2 = if ($localCheck) { $localCheck.Issues } else { 'brak wyniku weryfikacji' }
            Remove-Item -LiteralPath $localPart -Force -ErrorAction SilentlyContinue
            throw ("weryfikacja pobranego wyniku nieudana: " + $why2)
        }
        if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force }
        Move-Item -LiteralPath $localPart -Destination $target

        if (-not $KeepRemoteJob) {
            Remove-Item -LiteralPath $jobDone -Recurse -Force -ErrorAction SilentlyContinue
        }

        Write-Host ("  OK  {0}  ({1} MB, {2} s)" -f $status.resultName, [math]::Round($remoteSize / 1MB, 1), $status.seconds) -ForegroundColor Green
        $results.Add([pscustomobject]@{
            Name = $file.Name; Path = $file.FullName; Status = 'OK'; Target = $target
            Reason = $status.reason; SizeMB = [math]::Round($remoteSize / 1MB, 1); Seconds = $status.seconds
        })
    }
    catch {
        $msg = $_.Exception.Message
        Write-Host ("  BLAD  {0}" -f $msg) -ForegroundColor Red
        $results.Add([pscustomobject]@{
            Name = $file.Name; Path = $file.FullName; Status = 'ERROR'; Target = ''
            Reason = $msg; SizeMB = [math]::Round($file.Length / 1MB, 1); Seconds = 0
        })
        if ($DryRun) { throw }
    }
}

Write-Host ""
$ok = @($results | Where-Object { $_.Status -eq 'OK' }).Count
$skip = @($results | Where-Object { $_.Status -eq 'SKIP' }).Count
$err = @($results | Where-Object { $_.Status -eq 'ERROR' }).Count
Write-Host ("Gotowe. przekonwertowane=$ok, pominiete=$skip, bledy=$err") -ForegroundColor Green
$results | Format-Table Status, Name, SizeMB, Seconds, Reason -AutoSize -Wrap

if ($LogPath) {
    $logDir = Split-Path -Parent $LogPath
    if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    }
    $results | Select-Object Status, Name, Path, Target, Reason, SizeMB, Seconds |
        Export-Csv -LiteralPath $LogPath -NoTypeInformation -Encoding UTF8
}
