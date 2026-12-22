#requires -Version 5.1
<#
    worker-mini2.ps1 - worker kolejki konwersji na mini2 (Linux/Windows, pwsh/PowerShell).

    Obsluguje katalog kolejki udostepniany laptopowi (np. /home/daniel/Videos/_konwersja,
    na laptopie jako V:\_konwersja):
        incoming/<job>/source/<plik> + job.json   -> job gotowy do pracy
        running/<job>/                            -> job w trakcie konwersji
        done/<job>/<wynik>.mp4 + status.json      -> sukces
        failed/<job>/status.json                  -> blad

    Jeden job naraz (blokada plikiem .worker.lock). Parametr -Once przetwarza co
    najwyzej jeden job i konczy prace (do systemd timer).

    Uzycie:
        pwsh -NoProfile -File worker-mini2.ps1 -QueueRoot /home/daniel/Videos/_konwersja -Once
        pwsh -NoProfile -File worker-mini2.ps1 -QueueRoot ./_konwersja
#>

param(
    [string]$QueueRoot = (Join-Path $PSScriptRoot '_konwersja'),
    [switch]$Once,
    [int]$PollSeconds = 15
)

$ErrorActionPreference = 'Stop'

$kodekiFn = Join-Path $PSScriptRoot 'kodeki.ps1'
if (-not (Test-Path -LiteralPath $kodekiFn)) { throw "Nie znaleziono: $kodekiFn" }
. $kodekiFn

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-JsonAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Object
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $tmp = $Path + '.tmp'
    $json = $Object | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($tmp, $json, $utf8NoBom)
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    Move-Item -LiteralPath $tmp -Destination $Path
}

function Get-Sha256Hex {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

if (-not (Test-Path -LiteralPath $QueueRoot)) {
    New-Item -ItemType Directory -Force -Path $QueueRoot | Out-Null
}
$incoming = Join-Path $QueueRoot 'incoming'
$running  = Join-Path $QueueRoot 'running'
$done     = Join-Path $QueueRoot 'done'
$failed   = Join-Path $QueueRoot 'failed'
foreach ($d in @($incoming, $running, $done, $failed)) {
    if (-not (Test-Path -LiteralPath $d)) {
        New-Item -ItemType Directory -Force -Path $d | Out-Null
    }
}

# Blokada: tylko jeden worker/job naraz.
$lockPath = Join-Path $QueueRoot '.worker.lock'
try {
    $lockStream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
}
catch {
    Write-Host "Inny worker juz dziala (lock: $lockPath). Koncze."
    exit 0
}

function Test-JobInsideRoot {
    param([string]$Path, [string]$Root)
    $full = [System.IO.Path]::GetFullPath($Path)
    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $sep = [System.IO.Path]::DirectorySeparatorChar
    return ($full -eq $rootFull -or $full.StartsWith($rootFull + $sep, [System.StringComparison]::Ordinal))
}

function Move-ToFailed {
    param(
        [string]$JobId,
        [string]$RunDir,
        [string]$Reason,
        [string]$StartedAt = ''
    )
    $failDir = Join-Path $failed $JobId
    if (Test-Path -LiteralPath $failDir) { Remove-Item -LiteralPath $failDir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $failDir | Out-Null
    $status = [pscustomobject]@{
        state      = 'failed'
        jobId      = $JobId
        stateDetail = 'failed'
        startedAt  = $StartedAt
        finishedAt = (Get-Date).ToString('o')
        reason     = $Reason
    }
    Write-JsonAtomic -Path (Join-Path $failDir 'status.json') -Object $status
    if ($RunDir -and (Test-Path -LiteralPath $RunDir)) {
        Remove-Item -LiteralPath $RunDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    Write-Host ("  FAILED {0}: {1}" -f $JobId, $Reason) -ForegroundColor Red
}

function Invoke-OneJob {
    $jobDir = @(Get-ChildItem -LiteralPath $incoming -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'job.json') } |
        Sort-Object Name | Select-Object -First 1)
    if ($jobDir.Count -eq 0) { return $false }

    $srcDir = $jobDir[0]
    $jobId = $srcDir.Name
    $runDir = Join-Path $running $jobId
    if (Test-Path -LiteralPath $runDir) {
        Write-Host ("  Pomijam {0}: katalog running juz istnieje" -f $jobId) -ForegroundColor Yellow
        Remove-Item -LiteralPath $srcDir.FullName -Recurse -Force -ErrorAction SilentlyContinue
        return $true
    }
    Move-Item -LiteralPath $srcDir.FullName -Destination $runDir

    $startedAt = (Get-Date).ToString('o')
    $job = $null
    try {
        $jobPath = Join-Path $runDir 'job.json'
        $job = Get-Content -LiteralPath $jobPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason ("nie mozna odczytac job.json: " + $_.Exception.Message) -StartedAt $startedAt
        return $true
    }

    $sourceDir = Join-Path $runDir 'source'
    $sourceFiles = @(Get-ChildItem -LiteralPath $sourceDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '\.(part|compat\.mp4)$' })
    if ($sourceFiles.Count -ne 1) {
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason ("oczekiwano 1 pliku zrodlowego, jest {0}" -f $sourceFiles.Count) -StartedAt $startedAt
        return $true
    }
    $sourceFile = $sourceFiles[0]
    if (-not (Test-JobInsideRoot -Path $sourceFile.FullName -Root $runDir)) {
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason 'sciezka zrodla poza katalogiem joba' -StartedAt $startedAt
        return $true
    }

    if ($job.sourceName -and $sourceFile.Name -ne [string]$job.sourceName) {
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason 'nazwa pliku zrodlowego niezgodna z job.json' -StartedAt $startedAt
        return $true
    }
    if ($job.sourceSize -and $sourceFile.Length -ne [int64]$job.sourceSize) {
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason ("rozmiar zrodla {0} != {1}" -f $sourceFile.Length, $job.sourceSize) -StartedAt $startedAt
        return $true
    }
    if ($job.sourceSha256) {
        $srcHash = Get-Sha256Hex -Path $sourceFile.FullName
        if ($srcHash -ne ([string]$job.sourceSha256).ToLowerInvariant()) {
            Move-ToFailed -JobId $jobId -RunDir $runDir -Reason 'SHA256 zrodla niezgodny z job.json' -StartedAt $startedAt
            return $true
        }
    }

    $opts = $job.options
    $crf = if ($opts -and $null -ne $opts.crf) { [int]$opts.crf } else { 21 }
    $preset = if ($opts -and $opts.preset) { [string]$opts.preset } else { 'slow' }
    $level = if ($opts -and $opts.level) { [string]$opts.level } else { '4.0' }
    $maxHeight = if ($opts -and $null -ne $opts.maxHeight) { [int]$opts.maxHeight } else { 720 }
    $timeout = if ($opts -and $null -ne $opts.timeoutMinutes) { [int]$opts.timeoutMinutes } else { 180 }

    Write-Host ("  START {0}: {1}" -f $jobId, $sourceFile.Name) -ForegroundColor Cyan
    try {
        Test-FfmpegAvailable
        $res = ConvertTo-CompatibleMedia -Path $sourceFile.FullName -Crf $crf -Preset $preset -Level $level -KeepOriginal:$false -TimeoutMinutes $timeout -MaxHeight $maxHeight
    }
    catch {
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason ("wyjatek konwersji: " + $_.Exception.Message) -StartedAt $startedAt
        return $true
    }

    if (-not $res -or $res.Status -ne 'CONVERTED') {
        $why = if ($res) { "status=$($res.Status) reason=$($res.Reason)" } else { 'brak wyniku konwersji' }
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason $why -StartedAt $startedAt
        return $true
    }

    $resultPath = Join-Path $sourceDir ([string]$res.Name)
    if (-not (Test-Path -LiteralPath $resultPath)) {
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason 'brak pliku wyniku po konwersji' -StartedAt $startedAt
        return $true
    }

    $profileCheck = Test-OldTvProfile -Path $resultPath -MaxHeight $maxHeight
    if (-not $profileCheck -or -not $profileCheck.Compatible) {
        $why = if ($profileCheck) { $profileCheck.Issues } else { 'brak wyniku weryfikacji' }
        Move-ToFailed -JobId $jobId -RunDir $runDir -Reason ("weryfikacja profilu nieudana: " + $why) -StartedAt $startedAt
        return $true
    }

    $resultName = $resultPath | Split-Path -Leaf
    $resultSize = (Get-Item -LiteralPath $resultPath).Length
    $resultSha = Get-Sha256Hex -Path $resultPath
    $doneDir = Join-Path $done $jobId
    if (Test-Path -LiteralPath $doneDir) { Remove-Item -LiteralPath $doneDir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $doneDir | Out-Null
    Move-Item -LiteralPath $resultPath -Destination (Join-Path $doneDir $resultName)

    $status = [pscustomobject]@{
        state         = 'done'
        jobId         = $jobId
        startedAt     = $startedAt
        finishedAt    = (Get-Date).ToString('o')
        resultName    = $resultName
        resultSize    = $resultSize
        resultSha256  = $resultSha
        oldHeight     = $res.OldHeight
        newHeight     = $res.NewHeight
        seconds       = $res.Seconds
        reason        = $res.Reason
        profileCheck  = 'ok'
    }
    Write-JsonAtomic -Path (Join-Path $doneDir 'status.json') -Object $status
    Remove-Item -LiteralPath $runDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host ("  DONE {0}: {1} ({2} s)" -f $jobId, $resultName, $res.Seconds) -ForegroundColor Green
    return $true
}

Write-Host ("Worker kolejki: {0}" -f $QueueRoot) -ForegroundColor DarkGray
try {
    while ($true) {
        $worked = Invoke-OneJob
        if ($Once) { break }
        if (-not $worked) { Start-Sleep -Seconds $PollSeconds }
    }
}
finally {
    if ($lockStream) { $lockStream.Dispose() }
}
