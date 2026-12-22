# Redukcja rozdzielczości (720p) — plan implementacji

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Dodać do `kodeki.ps1` opcjonalny limit wysokości (`-MaxHeight`), aby przetworzyć cały folder istniejących materiałów do H.264/AAC/MP4 i wysokości ≤ 720 px.

**Architecture:** Rozszerzenie istniejących funkcji `ConvertTo-CompatibleMedia` i `Repair-MediaCodecs` o parametr `-MaxHeight` (domyślnie 0 = brak zmian). Plik kwalifikuje się do konwersji, gdy jest niezgodny kodekowo lub wyższy niż limit; skalowanie tylko w dół przez `scale=-2:<parzysta wysokość>`.

**Tech Stack:** PowerShell 5.1, ffmpeg/libx264, ffprobe.

**Spec:** `docs/superpowers/specs/2026-12-22-redukcja-rozdzielczosci-design.md`

## Global Constraints

- Zgodność z PowerShell 5.1 (bez `??`, `&&`, trójargumentowych).
- Kod i komunikaty w `kodeki.ps1` wyłącznie ASCII (bez polskich znaków diakrytycznych).
- `ffmpeg` i `ffprobe` wymagane w `PATH`; ścieżki względem skryptu.
- Nie zmieniać zachowania bez `-MaxHeight` (dotyczy też `pobierz.ps1`).
- Nie tykać `downloads/`; testy tylko w tymczasowym `_test-720`, usuniętym po weryfikacji.

## Review Focus

- **Nieparzyste wymiary / 4:3:** np. 1440×1080 lub 1918×1080 → wynik ma wysokość 720 i parzystą szerokość, bez zniekształceń.
- **Pion 1080×1920:** wynik o parzystej szerokości ≈405 (404 lub 406) × 720 (skalowanie w dół proporcjonalnie), nie 720×1280 ani rozciągnięcie.
- **Plik ≤720 ze złym kodekiem:** nadal transkodowany kodekowo, ale bez skalowania w górę.
- **Dźwięk nie-AAC lub brak dźwięku przy skalowaniu:** AAC 192k stereo albo `-an`; plik bez audio nie wywala konwersji.
- **Błąd/przerwanie konwersji:** oryginał nietknięty, plik `.compat.mp4` posprzątany, status `ERROR`.

---

### Task 1: `ConvertTo-CompatibleMedia` z limitem wysokości

**Files:**
- Modify: `kodeki.ps1:102-251` (funkcja `ConvertTo-CompatibleMedia`)
- Modify: `kodeki.ps1:1-23` (komentarz nagłówkowy)

**Interfaces:**
- Consumes: `Get-MediaInfo` (zwraca m.in. `Height`, `Compatible`, `Reason`).
- Produces: `ConvertTo-CompatibleMedia -Path <string> [-Crf 20] [-Preset fast] [-KeepOriginal] [-TimeoutMinutes 60] [-MaxHeight 0]`; wynikowe obiekty mają dodatkowe pola `OldHeight`, `NewHeight` (int).

- [ ] **Step 1: Przygotuj klipy testowe w `_test-720`**

```powershell
$d = Join-Path $PSScriptRoot '_test-720'; New-Item -ItemType Directory -Force $d | Out-Null
ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=1920x1080:rate=25:duration=1 -f lavfi -i sine=frequency=440:duration=1 -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$d\clip1080.mp4"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=1440x1080:rate=25:duration=1 -f lavfi -i sine=frequency=440:duration=1 -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$d\clip4x3.mp4"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=1080x1920:rate=25:duration=1 -f lavfi -i sine=frequency=440:duration=1 -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$d\pion.mp4"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=1280x720:rate=25:duration=1 -f lavfi -i sine=frequency=440:duration=1 -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$d\clip720.mp4"
```

- [ ] **Step 2: Uruchom test przed implementacją (ma się nie udać)**

Run:
```powershell
. .\kodeki.ps1; $r = ConvertTo-CompatibleMedia -Path _test-720\clip1080.mp4 -MaxHeight 720; $r | Format-List Status,Height
```
Expected: błąd `A parameter cannot be found that matches parameter name 'MaxHeight'` (lub `SKIP`, brak redukcji).

- [ ] **Step 3: Dodaj parametr i logikę skalowania**

W `ConvertTo-CompatibleMedia`:
- Dodaj parametr `[int]$MaxHeight = 0` na końcu listy parametrów.
- Po `$info = Get-MediaInfo -Path $Path` i obsłudze braku info oblicz:
  `$needsScale = ($MaxHeight -gt 0 -and $info.Height -gt $MaxHeight)`
- Warunek `SKIP`: `if ($info.Compatible -and -not $needsScale)`.
- Komponuj `$reason`: `$info.Reason` plus (gdy `$needsScale`) element `"wysokosc=$($info.Height)>$MaxHeight"` połączone przecinkiem; użyj go w wyniku `CONVERTED` i `SKIP`/`ERROR` gdzie dotąd było `$info.Reason`.
- Filtr wideo: gdy `$needsScale`, cel `$targetH = $MaxHeight - ($MaxHeight % 2)` i argumenty `'-vf', "scale=-2:$targetH"`; w przeciwnym razie dotychczasowe `'-vf', 'scale=trunc(iw/2)*2:trunc(ih/2)*2'`.
- Weryfikacja wyniku: odrzuć, gdy `-not $check` lub `-not $check.Compatible` lub (`$MaxHeight -gt 0 -and $check.Height -gt $MaxHeight`), komunikat `'weryfikacja wyniku nieudana'`.
- We wszystkich obiektach zwracanych przez funkcję dodaj `OldHeight = $info.Height` (0 gdy brak info), `NewHeight = $check.Height` dla `CONVERTED`, `$info.Height` dla `SKIP`, 0 dla `ERROR`.

- [ ] **Step 4: Zweryfikuj redukcję i przypadki brzegowe**

```powershell
. .\kodeki.ps1
$r1080 = ConvertTo-CompatibleMedia -Path _test-720\clip1080.mp4 -MaxHeight 720
$r43   = ConvertTo-CompatibleMedia -Path _test-720\clip4x3.mp4   -MaxHeight 720
$rPion = ConvertTo-CompatibleMedia -Path _test-720\pion.mp4      -MaxHeight 720
$r720  = ConvertTo-CompatibleMedia -Path _test-720\clip720.mp4   -MaxHeight 720
foreach ($p in 'clip1080','clip4x3','pion','clip720') { $i = Get-MediaInfo "_test-720\$p.mp4"; "{0}: {1}x{2} compat={3}" -f $p,$i.Width,$i.Height,$i.Compatible }
```
Expected:
- `clip1080`: `Status=CONVERTED`, `OldHeight=1080`, `NewHeight=720`, plik `1280x720 compat=True`.
- `clip4x3`: plik `960x720 compat=True` (szerokość parzysta).
- `pion`: plik o parzystej szerokości `404x720` lub `406x720`, `compat=True`.
- `clip720`: `Status=SKIP`, plik bez zmian `1280x720`.

- [ ] **Step 5: Zweryfikuj dźwięk nie-AAC i brak dźwięku**

```powershell
ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=1920x1080:rate=25:duration=1 -c:v libx264 -pix_fmt yuv420p _test-720\bez-audio.mp4
ffmpeg -hide_banner -loglevel error -y -i _test-720\pion.mp4 -f lavfi -i sine=frequency=440:duration=1 -c:v copy -c:a libmp3lame _test-720\mp3.mp4
. .\kodeki.ps1
$a = ConvertTo-CompatibleMedia -Path _test-720\bez-audio.mp4 -MaxHeight 720
$m = ConvertTo-CompatibleMedia -Path _test-720\mp3.mp4 -MaxHeight 720
$ia = Get-MediaInfo _test-720\bez-audio.mp4; $im = Get-MediaInfo _test-720\mp3.mp4
"bez-audio: $($a.Status) $($ia.Height) audio='$($ia.AudioCodec)' compat=$($ia.Compatible)"
"mp3: $($m.Status) $($im.Height) audio=$($im.AudioCodec) compat=$($im.Compatible)"
```
Expected: `bez-audio: CONVERTED 720 audio='' compat=True`; `mp3: CONVERTED 720 audio=aac compat=True`.

- [ ] **Step 6: Regresja — bez `-MaxHeight` zachowanie jak dziś**

```powershell
. .\kodeki.ps1
$r = ConvertTo-CompatibleMedia -Path _test-720\clip720.mp4
```
Expected: `Status=SKIP`; brak plików `.compat.mp4` w `_test-720`.

- [ ] **Step 7: Commit**

```bash
git add kodeki.ps1
git commit -m "feat: add optional max height scaling to ConvertTo-CompatibleMedia"
```

---

### Task 2: `Repair-MediaCodecs` z `-MaxHeight`, powodami i logiem

**Files:**
- Modify: `kodeki.ps1:253-335` (funkcja `Repair-MediaCodecs`)

**Interfaces:**
- Consumes: `ConvertTo-CompatibleMedia ... [-MaxHeight <int>]` (Task 1), `Get-MediaInfo`.
- Produces: `Repair-MediaCodecs -Path <string> [-Recurse] [-Apply] [-Since <datetime>] [-Crf 20] [-Preset fast] [-KeepOriginal] [-TimeoutMinutes 60] [-LogPath <string>] [-MaxHeight 0]`; obiekty wynikowe i CSV zawierają `OldHeight`, `NewHeight`.

- [ ] **Step 1: Uruchom test przed implementacją (ma się nie udać)**

Run:
```powershell
. .\kodeki.ps1
Repair-MediaCodecs -Path _test-720 -MaxHeight 720
```
Expected: błąd o braku parametru `MaxHeight`.

- [ ] **Step 2: Dodaj parametr i kryterium kwalifikacji**

W `Repair-MediaCodecs`:
- Dodaj parametr `[int]$MaxHeight = 0`.
- W pętli po `$info`: `$tooHigh = ($MaxHeight -gt 0 -and $info.Height -gt $MaxHeight)`.
- Zamiast `if ($info.Compatible) { continue }` użyj `if ($info.Compatible -and -not $tooHigh) { continue }`.
- Zbuduj `$reason`: `$info.Reason`, a gdy `$tooHigh`, dopisz `"wysokosc=$($info.Height)>$MaxHeight"` (połączone `', '`).
- Użyj `$reason` w komunikacie dry-run, w obiekcie `DRYRUN` i przekaż `-MaxHeight $MaxHeight` do `ConvertTo-CompatibleMedia`.
- Dodaj `OldHeight`/`NewHeight` do obiektów błędów/dry-run (dla `DRYRUN` `OldHeight=NewHeight=$info.Height`, dla błędów `0`) oraz do kolumn `Export-Csv`: `Name, Status, Reason, OldVideo, OldAudio, NewVideo, NewAudio, OldHeight, NewHeight, SizeMB, Seconds`.

- [ ] **Step 3: Zweryfikuj dry-run, `-Apply` i log**

Przygotuj świeży folder (skasuj `_test-720` z Task 1 lub wygeneruj ponownie `clip1080.mp4` i `clip720.mp4` jak w Task 1 Step 1) i uruchom:
```powershell
. .\kodeki.ps1
$dry = Repair-MediaCodecs -Path _test-720 -MaxHeight 720
$dry | Format-Table Name,Status,Reason,OldHeight,NewHeight
$app = Repair-MediaCodecs -Path _test-720 -MaxHeight 720 -Apply -LogPath _test-720\log.csv
$app | Format-Table Name,Status,OldHeight,NewHeight
Import-Csv _test-720\log.csv | Format-Table Name,Status,OldHeight,NewHeight
Get-ChildItem _test-720 -Filter *.compat.mp4
```
Expected:
- Dry-run: tylko `clip1080.mp4` ze statusem `DRYRUN`, `Reason` zawiera `wysokosc=1080>720`; `clip720.mp4` nie występuje.
- Apply: `clip1080.mp4` `CONVERTED` `1080 → 720`; `clip720.mp4` nie występuje (pominięty); brak `.compat.mp4`.
- CSV ma kolumny `OldHeight`,`NewHeight`.

- [ ] **Step 4: Regresja — bez `-MaxHeight`**

```powershell
. .\kodeki.ps1
$res = Repair-MediaCodecs -Path _test-720
"wynikow: $($res.Count)"
Repair-MediaCodecs -Path _test-720 -MaxHeight 720 | Format-Table Name,Status,Reason
```
Expected: `wynikow: 0` (oba pliki zgodne kodekowo i ≤720, więc nic do naprawy).

- [ ] **Step 5: Commit**

```bash
git add kodeki.ps1
git commit -m "feat: add max height option to folder-wide codec repair"
```

---

### Task 3: Dokumentacja i finalne sprzątanie

**Files:**
- Modify: `README.md` (sekcja o naprawie kodeków / nowa podsekcja o redukcji rozdzielczości)

**Interfaces:**
- Consumes: `Repair-MediaCodecs ... -MaxHeight <int> [-Apply]` (Task 2).

- [ ] **Step 1: Dopisz sekcję do `README.md`**

Po sekcji „Naprawa kodeków w istniejącej bibliotece” dodaj podsekcję (normalna polszczyzna z diakrytykami) opisującą:
- cel: redukcja materiałów 2160p/1080p do wysokości ≤ 720 px z zachowaniem proporcji, razem z wymogiem H.264/AAC/MP4;
- przykład:
  ```powershell
  . .\kodeki.ps1
  Repair-MediaCodecs -Path downloads -Recurse -MaxHeight 720          # podgląd
  Repair-MediaCodecs -Path downloads -Recurse -MaxHeight 720 -Apply   # konwersja
  ```
- pliki zgodne kodekowo i ≤ 720 są pomijane; `-KeepOriginal`, `-LogPath`, pionowe filmy i skalowanie tylko w dół.

- [ ] **Step 2: Finalna weryfikacja i sprzątanie**

```powershell
Remove-Item -Recurse -Force _test-720 -ErrorAction SilentlyContinue
. .\kodeki.ps1
Get-Command ConvertTo-CompatibleMedia, Repair-MediaCodecs | Out-Null
(Get-Content .\kodeki.ps1 -Raw) -match '[^\x00-\x7F]'
git status --short
```
Expected: `_test-720` nie istnieje; składnia się ładuje; w `kodeki.ps1` brak znaków spoza ASCII (wynik `False`); w `git status` tylko `README.md` i pliki w `docs/superpowers/`.

- [ ] **Step 3: Commit**

```bash
git add README.md docs/superpowers/specs/2026-12-22-redukcja-rozdzielczosci-design.md docs/superpowers/plans/2026-12-22-redukcja-rozdzielczosci.md
git commit -m "docs: describe resolution reduction to 720p"
```
