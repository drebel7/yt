#requires -Version 5.1
<#
    kodeki.ps1 - kontrola i naprawa kodekow pod stare odtwarzacze.

    Po co: yt-dlp potrafi czasem sciagnac VP9/AV1 (mimo preferencji H.264),
    a stary odtwarzacz DVD/Blu-ray lub telewizor takich plikow nie odtworzy.
    Ten plik sprawdza strumienie (ffprobe) i w razie potrzeby transkoduje
    do H.264 + AAC w MP4 (ffmpeg). Dziala na Windows (PowerShell 5.1/7)
    i Linux/macOS (pwsh 7).

    Audio: wybierana jest pierwsza polska sciezka (gdy istnieje); jesli nie ma
    zadnej polskiej - pierwsza sciezka audio. Do wyniku trafia tez co najwyzej
    jedna tekstowa sciezka napisow (pierwsza polska, inaczej pierwsza).

    Funkcje:
      Get-MediaInfo            - odczyt kodekow/rozdzielczosci/czasu (ffprobe).
      Test-MediaCompatible     - czy plik jest zgodny (H.264, yuv420p, AAC, MP4).
      Test-OldTvProfile        - raport zgodnosci z profilem starego TV (plik/katalog).
      ConvertTo-CompatibleMedia - transkoduje jeden plik, weryfikuje wynik;
                                 domyslnie ogranicza wysokosc do 720p
                                 (-MaxHeight 0 wylacza limit).
      Repair-MediaCodecs       - przechodzi katalog; domyslnie dry-run.

    Uzycie reczne:
        . .\kodeki.ps1
        Repair-MediaCodecs -Path 'downloads' -Recurse              # podglad
        Repair-MediaCodecs -Path 'downloads' -Recurse -Apply       # naprawa

    Uwaga: transkodowanie jest kosztowne (czas CPU), a nazwa wyniku dostaje
    sufiks ustawien, np. _h264-l4.0-crf21-slow-720p-aac.mp4. Oryginal jest
    domyslnie zachowywany jako .orig (-KeepOriginal); usuniecie oryginalu
    po sukcesie: -KeepOriginal:$false.
#>

$script:MediaExtensions = @('.mp4', '.m4v', '.mkv', '.webm', '.mov', '.avi')

function Test-FfmpegAvailable {
    [CmdletBinding()]
    param()
    foreach ($exe in 'ffmpeg', 'ffprobe') {
        if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) {
            throw "Nie znaleziono '$exe' w PATH. Zainstaluj ffmpeg i dodaj do PATH."
        }
    }
}

function Get-MediaInfo {
    <#
    .SYNOPSIS
        Zwraca informacje o strumieniach pliku multimedialnego (albo $null).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) { return $null }

    $raw = & ffprobe -v error -show_entries 'stream=index,codec_type,codec_name,profile,level,pix_fmt,width,height,channels,sample_rate' -show_entries 'stream_tags=language,title' -show_entries 'format=duration,format_name' -of json -- $Path 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $raw) { return $null }

    try { $data = ($raw -join "`n") | ConvertFrom-Json }
    catch { return $null }

    $videoAll = @($data.streams | Where-Object { $_.codec_type -eq 'video' })
    $audioAll = @($data.streams | Where-Object { $_.codec_type -eq 'audio' })
    $subAll   = @($data.streams | Where-Object { $_.codec_type -eq 'subtitle' })
    $video = @($videoAll | Select-Object -First 1)
    $audio = @($audioAll | Select-Object -First 1)

    $audioStreams = @($audioAll | ForEach-Object {
        [pscustomobject]@{
            Index    = [int]$_.index
            Codec    = [string]$_.codec_name
            Channels = [int]$_.channels
            Language = if ($_.tags -and $_.tags.language) { [string]$_.tags.language } else { '' }
            Title    = if ($_.tags -and $_.tags.title) { [string]$_.tags.title } else { '' }
        }
    })
    $subtitleStreams = @($subAll | ForEach-Object {
        [pscustomobject]@{
            Index    = [int]$_.index
            Codec    = [string]$_.codec_name
            Language = if ($_.tags -and $_.tags.language) { [string]$_.tags.language } else { '' }
            Title    = if ($_.tags -and $_.tags.title) { [string]$_.tags.title } else { '' }
        }
    })

    $videoCodec = if ($video.Count -gt 0) { [string]$video[0].codec_name } else { '' }
    $videoLevel = if ($video.Count -gt 0 -and $video[0].level) { [int]$video[0].level } else { 0 }
    $audioCodec = if ($audio.Count -gt 0) { [string]$audio[0].codec_name } else { '' }
    $audioLang  = if ($audioStreams.Count -gt 0) { $audioStreams[0].Language } else { '' }
    $pixFmt     = if ($video.Count -gt 0) { [string]$video[0].pix_fmt } else { '' }
    $container  = [string]$data.format.format_name

    $reasons = @()
    if ($videoCodec -ne 'h264') { $reasons += "obraz=$videoCodec" }
    if ($videoAll.Count -gt 1) { $reasons += "wideo=$($videoAll.Count) sciezek" }
    if ($videoCodec -eq 'h264' -and ($videoLevel -le 0 -or $videoLevel -gt 40)) {
        $lvlText = if ($videoLevel -gt 0) { '{0}.{1}' -f [int][math]::Floor($videoLevel / 10), ($videoLevel % 10) } else { 'brak' }
        $reasons += "poziom=$lvlText"
    }
    if ($pixFmt -and $pixFmt -ne 'yuv420p' -and $pixFmt -ne 'yuvj420p') { $reasons += "pix_fmt=$pixFmt" }
    if ($audioCodec -and $audioCodec -ne 'aac') { $reasons += "dzwiek=$audioCodec" }
    if ($audioAll.Count -gt 1) { $reasons += "audio=$($audioAll.Count) sciezki" }
    foreach ($a in $audioStreams) {
        if ($a.Channels -gt 2) { $reasons += "kanaly=$($a.Channels)" }
    }
    if ($subAll.Count -gt 1) { $reasons += "napisy=$($subAll.Count)" }
    foreach ($s in $subtitleStreams) {
        if ($s.Codec -ne 'mov_text') { $reasons += "napisy=$($s.Codec)" }
    }
    if ($container -notmatch 'mp4') { $reasons += "kontener=$container" }
    $reasons = @($reasons | Select-Object -Unique)

    [pscustomobject]@{
        Path         = $Path
        Container    = $container
        DurationSec  = [double]$data.format.duration
        VideoCodec   = $videoCodec
        VideoProfile = if ($video.Count -gt 0) { [string]$video[0].profile } else { '' }
        VideoLevel   = $videoLevel
        PixFmt       = $pixFmt
        Width        = if ($video.Count -gt 0) { [int]$video[0].width } else { 0 }
        Height       = if ($video.Count -gt 0) { [int]$video[0].height } else { 0 }
        AudioCodec   = $audioCodec
        AudioChannels = if ($audio.Count -gt 0) { [int]$audio[0].channels } else { 0 }
        AudioLanguage = $audioLang
        VideoStreamCount = $videoAll.Count
        AudioStreamCount = $audioAll.Count
        SubtitleStreamCount = $subAll.Count
        AudioStreams = $audioStreams
        SubtitleStreams = $subtitleStreams
        Compatible   = ($reasons.Count -eq 0)
        Reason       = ($reasons -join ', ')
    }
}

function Test-OldTvProfile {
    <#
    .SYNOPSIS
        Sprawdza plik lub katalog z podkatalogami pod profil starego telewizora.
    .DESCRIPTION
        Profil: kontener MP4, H.264 (dowolny profil), poziom <= 4.0, yuv420p,
        wysokosc <= MaxHeight (domyslnie 720), AAC (mono/stereo), jedna sciezka
        audio, maksymalnie jedna tekstowa sciezka napisow (mov_text).
        Zwraca obiekty z polami Compatible i Issues/Reason.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,

        [int]$MaxHeight = 720
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw "Nie znaleziono: $Path" }

    $item = Get-Item -LiteralPath $Path
    if ($item.PSIsContainer) {
        $files = @(Get-ChildItem -LiteralPath $item.FullName -File -Recurse -Force -ErrorAction SilentlyContinue |
            Where-Object {
                $script:MediaExtensions -contains $_.Extension.ToLowerInvariant() -and
                $_.Name -notmatch '\.orig\.[^.]+$' -and
                $_.DirectoryName -notmatch '[\\/]\.(archives|staging)([\\/]|$)'
            } | Sort-Object FullName)
    }
    else {
        $files = @($item)
    }

    foreach ($file in $files) {
        $info = Get-MediaInfo -Path $file.FullName
        if (-not $info) {
            $err = 'nie mozna odczytac pliku'
            [pscustomobject]@{
                Name = $file.Name; Path = $file.FullName; Compatible = $false
                Issues = $err; Reason = $err
                SizeMB = [math]::Round($file.Length / 1MB, 1)
                Container = ''; Width = 0; Height = 0
                VideoCodec = ''; VideoProfile = ''; VideoLevel = ''; PixFmt = ''
                AudioCodec = ''; AudioChannels = 0; AudioLanguage = ''
                AudioStreams = 0; SubtitleStreams = 0
            }
            continue
        }

        $issues = New-Object System.Collections.Generic.List[string]
        if ($info.Container -notmatch 'mp4') { $issues.Add("kontener=$($info.Container)") }
        if ($info.VideoStreamCount -ne 1) { $issues.Add("wideo=$($info.VideoStreamCount) sciezek") }
        if ($info.VideoCodec -ne 'h264') { $issues.Add("obraz=$($info.VideoCodec)") }
        $lvlText = if ($info.VideoLevel -gt 0) { '{0}.{1}' -f [int][math]::Floor($info.VideoLevel / 10), ($info.VideoLevel % 10) } else { 'brak' }
        if ($info.VideoCodec -eq 'h264') {
            if ($info.VideoLevel -le 0) { $issues.Add('poziom=brak') }
            elseif ($info.VideoLevel -gt 40) { $issues.Add("poziom=$lvlText") }
        }
        if ($info.PixFmt -and $info.PixFmt -ne 'yuv420p' -and $info.PixFmt -ne 'yuvj420p') { $issues.Add("pix_fmt=$($info.PixFmt)") }
        if ($MaxHeight -gt 0 -and $info.Height -gt $MaxHeight) { $issues.Add("wysokosc=$($info.Height)>$MaxHeight") }
        if ($info.AudioStreamCount -eq 0) { $issues.Add('brak audio') }
        if ($info.AudioStreamCount -gt 1) { $issues.Add("audio=$($info.AudioStreamCount) sciezek") }
        foreach ($a in @($info.AudioStreams)) {
            if ($a.Codec -ne 'aac') { $issues.Add("dzwiek=$($a.Codec)") }
            if ($a.Channels -gt 2) { $issues.Add("kanaly=$($a.Channels)") }
        }
        if ($info.SubtitleStreamCount -gt 1) { $issues.Add("napisy=$($info.SubtitleStreamCount)") }
        foreach ($s in @($info.SubtitleStreams)) {
            if ($s.Codec -ne 'mov_text') { $issues.Add("napisy=$($s.Codec)") }
        }
        $issueList = @($issues | Select-Object -Unique)
        $reason = ($issueList -join ', ')

        [pscustomobject]@{
            Name = $file.Name
            Path = $file.FullName
            Compatible = ($issueList.Count -eq 0)
            Issues = $reason
            Reason = $reason
            SizeMB = [math]::Round($file.Length / 1MB, 1)
            Container = $info.Container
            Width = $info.Width
            Height = $info.Height
            VideoCodec = $info.VideoCodec
            VideoProfile = $info.VideoProfile
            VideoLevel = $lvlText
            PixFmt = $info.PixFmt
            AudioCodec = $info.AudioCodec
            AudioChannels = $info.AudioChannels
            AudioLanguage = $info.AudioLanguage
            AudioStreams = $info.AudioStreamCount
            SubtitleStreams = $info.SubtitleStreamCount
        }
    }
}

function Test-PolishTag {
    param([string]$Language, [string]$Title)
    $lang = ([string]$Language).Trim().ToLowerInvariant()
    if ($lang -match '^(pol|pl)([-_]|$)') { return $true }
    if ($Title -and $Title -match '(?i)\b(polish|polski|polska|polskie)\b') { return $true }
    return $false
}

function Select-AudioStream {
    param($AudioStreams)
    $list = @($AudioStreams)
    if ($list.Count -eq 0) { return $null }
    $polish = @($list | Where-Object { Test-PolishTag -Language $_.Language -Title $_.Title })
    if ($polish.Count -ge 1) { return $polish[0] }
    return $list[0]
}

function Select-SubtitleStream {
    param($SubtitleStreams)
    $textCodecs = @('subrip', 'srt', 'ass', 'ssa', 'webvtt', 'mov_text', 'text')
    $text = @($SubtitleStreams | Where-Object { $textCodecs -contains ([string]$_.Codec).ToLowerInvariant() })
    if ($text.Count -eq 0) { return $null }
    $polish = @($text | Where-Object { Test-PolishTag -Language $_.Language -Title $_.Title })
    if ($polish.Count -ge 1) { return $polish[0] }
    return $text[0]
}

function Test-MediaCompatible {
    <#
    .SYNOPSIS
        $true, gdy plik jest H.264/yuv420p + AAC w kontenerze MP4.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path
    )

    $info = Get-MediaInfo -Path $Path
    if (-not $info) { return $false }
    return $info.Compatible
}

function ConvertTo-CompatibleMedia {
    <#
    .SYNOPSIS
        Transkoduje jeden plik do H.264 (Main) + AAC w MP4.
    .DESCRIPTION
        Zapisuje wynik do pliku tymczasowego, weryfikuje go ffprobe i dopiero
        wtedy zastepuje oryginal. Przy bledzie oryginal zostaje nietkniety.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,

        [int]$Crf = 21,
        [string]$Preset = 'slow',
        [string]$Level = '4.0',
        [switch]$KeepOriginal = $true,
        [int]$TimeoutMinutes = 60,
        [int]$MaxHeight = 720
    )

    Test-FfmpegAvailable

    $info = Get-MediaInfo -Path $Path
    if (-not $info) {
        return [pscustomobject]@{ Name = (Split-Path -Leaf $Path); Status = 'ERROR'; Reason = 'nie mozna odczytac pliku'; OldVideo = ''; OldAudio = ''; NewVideo = ''; NewAudio = ''; SizeMB = 0; OldHeight = 0; NewHeight = 0 }
    }

    $needsScale = ($MaxHeight -gt 0 -and $info.Height -gt $MaxHeight)
    $reason = $info.Reason
    if ($needsScale) {
        $scaleReason = "wysokosc=$($info.Height)>$MaxHeight"
        if ($reason) { $reason = "$reason, $scaleReason" } else { $reason = $scaleReason }
    }

    if ($info.Compatible -and -not $needsScale) {
        return [pscustomobject]@{ Name = (Split-Path -Leaf $Path); Status = 'SKIP'; Reason = $reason; OldVideo = $info.VideoCodec; OldAudio = $info.AudioCodec; NewVideo = $info.VideoCodec; NewAudio = $info.AudioCodec; SizeMB = [math]::Round((Get-Item -LiteralPath $Path).Length / 1MB, 1); OldHeight = $info.Height; NewHeight = $info.Height }
    }

    $dir  = Split-Path -Parent $Path
    if (-not $dir) { $dir = '.' }
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    $selectedAudio = Select-AudioStream -AudioStreams $info.AudioStreams
    $selectedSub = Select-SubtitleStream -SubtitleStreams $info.SubtitleStreams
    $safePreset = ($Preset -replace '[^A-Za-z0-9._-]', '')
    $safeLevel = ($Level -replace '[^A-Za-z0-9._-]', '')
    $tagParts = @('h264', "l$safeLevel", "crf$Crf", $safePreset)
    if ($MaxHeight -gt 0) { $tagParts += ("{0}p" -f ($MaxHeight - ($MaxHeight % 2))) }
    if ($selectedAudio) { $tagParts += 'aac' } else { $tagParts += 'noaudio' }
    $tag = ($tagParts -join '-')
    $tmp  = Join-Path $dir ($base + '.compat.mp4')
    $target = Join-Path $dir ($base + '_' + $tag + '.mp4')

    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }

    $ffArgs = @(
        '-hide_banner', '-loglevel', 'warning', '-nostdin', '-y'
        '-i', $Path
        '-map', '0:v:0'
    )
    if ($selectedAudio) { $ffArgs += @('-map', "0:$($selectedAudio.Index)") }
    if ($selectedSub) { $ffArgs += @('-map', "0:$($selectedSub.Index)") }

    $vf = 'scale=trunc(iw/2)*2:trunc(ih/2)*2'
    if ($needsScale) {
        $targetH = $MaxHeight - ($MaxHeight % 2)
        $vf = "scale=-2:$targetH"
    }

    $ffArgs += @(
        '-c:v', 'libx264'
        '-preset', $Preset
        '-crf', [string]$Crf
        '-profile:v', 'main'
        '-level:v', $Level
        '-pix_fmt', 'yuv420p'
        '-vf', $vf
        '-movflags', '+faststart'
        '-map_metadata', '0'
    )

    if ($selectedAudio -and $selectedAudio.Codec -eq 'aac' -and $selectedAudio.Channels -le 2) {
        $ffArgs += @('-c:a', 'copy')
    }
    elseif ($selectedAudio) {
        $ffArgs += @('-c:a', 'aac', '-b:a', '192k', '-ac', '2')
    }
    else {
        $ffArgs += @('-an')
    }
    if ($selectedSub) {
        $ffArgs += @('-c:s', 'mov_text')
        if ($selectedSub.Language) { $ffArgs += @('-metadata:s:s:0', "language=$($selectedSub.Language)") }
    }

    $ffArgs += @($tmp)

    # ffmpeg uruchamiamy przez System.Diagnostics.Process: wlasne cytowanie
    # argumentow (sciezki ze spacjami!), asynchroniczny odczyt strumieni
    # (brak blokady na potoku) i limit czasu na plik.
    $started = Get-Date
    $timedOut = $false
    $code = -1
    $ffmpegMessage = ''

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = (Get-Command ffmpeg -ErrorAction Stop).Source
    if ($psi.PSObject.Properties['ArgumentList']) {
        foreach ($a in $ffArgs) { [void]$psi.ArgumentList.Add([string]$a) }
    }
    else {
        $argString = ($ffArgs | ForEach-Object {
            $a = [string]$_
            if ($a -match '\s') { '"' + $a + '"' } else { $a }
        }) -join ' '
        $psi.Arguments = $argString
    }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()

    if (-not $proc.WaitForExit($TimeoutMinutes * 60 * 1000)) {
        $timedOut = $true
        try { $proc.Kill() } catch { }
        try { $proc.WaitForExit(10000) | Out-Null } catch { }
    }
    else {
        $code = $proc.ExitCode
    }
    $elapsed = (Get-Date) - $started

    try { [void]$outTask.Result } catch { }
    try {
        $errText = [string]$errTask.Result
        $errLines = @($errText -split "`r?`n" | Where-Object { $_.Trim() })
        if ($errLines.Count -gt 0) {
            $ffmpegMessage = $errLines[$errLines.Count - 1].Trim()
            if ($ffmpegMessage.Length -gt 140) { $ffmpegMessage = $ffmpegMessage.Substring(0, 140) }
        }
    }
    catch { }

    if ($code -ne 0 -or -not (Test-Path -LiteralPath $tmp)) {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        $reason = if ($timedOut) { "przekroczono limit $TimeoutMinutes min" } elseif ($ffmpegMessage) { $ffmpegMessage } else { "ffmpeg kod $code" }
        return [pscustomobject]@{ Name = (Split-Path -Leaf $Path); Status = 'ERROR'; Reason = $reason; OldVideo = $info.VideoCodec; OldAudio = $info.AudioCodec; NewVideo = ''; NewAudio = ''; SizeMB = 0; OldHeight = $info.Height; NewHeight = 0 }
    }

    $check = Get-MediaInfo -Path $tmp
    if (-not $check -or -not $check.Compatible -or $check.VideoStreamCount -ne 1 -or $check.AudioStreamCount -gt 1 -or $check.SubtitleStreamCount -gt 1 -or ($MaxHeight -gt 0 -and $check.Height -gt $MaxHeight)) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        return [pscustomobject]@{ Name = (Split-Path -Leaf $Path); Status = 'ERROR'; Reason = 'weryfikacja wyniku nieudana'; OldVideo = $info.VideoCodec; OldAudio = $info.AudioCodec; NewVideo = ''; NewAudio = ''; SizeMB = 0; OldHeight = $info.Height; NewHeight = 0 }
    }

    if ($KeepOriginal) {
        $backup = Join-Path $dir ($base + '.orig' + [System.IO.Path]::GetExtension($Path))
        if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force }
        Move-Item -LiteralPath $Path -Destination $backup
    }
    else {
        Remove-Item -LiteralPath $Path -Force
    }

    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue }
    Move-Item -LiteralPath $tmp -Destination $target

    return [pscustomobject]@{
        Name      = (Split-Path -Leaf $target)
        Status    = 'CONVERTED'
        Reason    = $reason
        OldVideo  = $info.VideoCodec
        OldAudio  = $info.AudioCodec
        NewVideo  = $check.VideoCodec
        NewAudio  = $check.AudioCodec
        SizeMB    = [math]::Round((Get-Item -LiteralPath $target).Length / 1MB, 1)
        Seconds   = [math]::Round($elapsed.TotalSeconds, 1)
        OldHeight = $info.Height
        NewHeight = $check.Height
    }
}

function Repair-MediaCodecs {
    <#
    .SYNOPSIS
        Sprawdza kodeki w katalogu i (z -Apply) transkoduje niezgodne pliki.
    .DESCRIPTION
        Domyslnie tylko raportuje (dry-run). -Since ogranicza sie do plikow
        zmodyfikowanych po danej dacie (przydatne po pobraniu). -WhatIf nie jest
        potrzebne: bez -Apply nic nie jest zmieniane. -MaxHeight (domyslnie
        720) ogranicza wysokosc obrazu; 0 wylacza limit.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,

        [switch]$Recurse,
        [switch]$Apply,

        [datetime]$Since,
        [int]$Crf = 21,
        [string]$Preset = 'slow',
        [string]$Level = '4.0',
        [switch]$KeepOriginal = $true,
        [int]$TimeoutMinutes = 60,
        [string]$LogPath,
        [int]$MaxHeight = 720
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw "Nie znaleziono: $Path" }
    Test-FfmpegAvailable

    $item = Get-Item -LiteralPath $Path
    if ($item.PSIsContainer) {
        $files = @(Get-ChildItem -LiteralPath $item.FullName -File -Recurse:$Recurse -Force -ErrorAction SilentlyContinue |
            Where-Object {
                $script:MediaExtensions -contains $_.Extension.ToLowerInvariant() -and
                $_.Name -notmatch '\.orig\.[^.]+$' -and
                $_.DirectoryName -notmatch '[\\/]\.(archives|staging)([\\/]|$)'
            })
    }
    else {
        $files = @($item)
    }

    if ($PSBoundParameters.ContainsKey('Since')) {
        $files = @($files | Where-Object { $_.LastWriteTime -ge $Since })
    }

    $files = @($files | Sort-Object FullName)
    $results = New-Object System.Collections.Generic.List[object]

    foreach ($file in $files) {
        $info = Get-MediaInfo -Path $file.FullName
        if (-not $info) {
            $results.Add([pscustomobject]@{ Name = $file.Name; Status = 'ERROR'; Reason = 'brak danych'; OldVideo = ''; OldAudio = ''; NewVideo = ''; NewAudio = ''; SizeMB = 0; OldHeight = 0; NewHeight = 0 })
            continue
        }
        $tooHigh = ($MaxHeight -gt 0 -and $info.Height -gt $MaxHeight)
        if ($info.Compatible -and -not $tooHigh) { continue }

        $reason = $info.Reason
        if ($tooHigh) {
            $scaleReason = "wysokosc=$($info.Height)>$MaxHeight"
            if ($reason) { $reason = "$reason, $scaleReason" } else { $reason = $scaleReason }
        }

        if (-not $Apply) {
            Write-Host ("  DO NAPRAWY  {0}  ({1})" -f $file.Name, $reason) -ForegroundColor Yellow
            $results.Add([pscustomobject]@{ Name = $file.Name; Status = 'DRYRUN'; Reason = $reason; OldVideo = $info.VideoCodec; OldAudio = $info.AudioCodec; NewVideo = ''; NewAudio = ''; SizeMB = [math]::Round($file.Length / 1MB, 1); OldHeight = $info.Height; NewHeight = $info.Height })
            continue
        }

        Write-Host ("  TRANSKOD  {0}  ({1})" -f $file.Name, $reason) -ForegroundColor Cyan
        $result = ConvertTo-CompatibleMedia -Path $file.FullName -Crf $Crf -Preset $Preset -Level $Level -KeepOriginal:$KeepOriginal -TimeoutMinutes $TimeoutMinutes -MaxHeight $MaxHeight
        if ($result.Status -eq 'CONVERTED') {
            Write-Host ("  OK        {0}  ({1} MB, {2} s)" -f $result.Name, $result.SizeMB, $result.Seconds) -ForegroundColor Green
        }
        else {
            Write-Host ("  BLAD      {0}  ({1})" -f $result.Name, $result.Reason) -ForegroundColor Red
        }
        $results.Add($result)
    }

    if ($LogPath -and $results.Count -gt 0) {
        $logDir = Split-Path -Parent $LogPath
        if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {
            New-Item -ItemType Directory -Force -Path $logDir | Out-Null
        }
        $results | Select-Object Name, Status, Reason, OldVideo, OldAudio, NewVideo, NewAudio, OldHeight, NewHeight, SizeMB, Seconds |
            Export-Csv -LiteralPath $LogPath -NoTypeInformation -Encoding UTF8
    }

    return $results.ToArray()
}
