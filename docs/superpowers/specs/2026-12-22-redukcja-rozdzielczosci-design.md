# Redukcja rozdzielczości materiałów na dysku (do 720p)

Data: 2026-12-22

## Cel i dlaczego

Część materiałów na dysku ma 2160p lub 1080p, a optymalizujemy pod ekran 720p.
Potrzebujemy narzędzia do jednorazowego przetworzenia całego wskazanego folderu
(istniejąca biblioteka, niezwiązane z `pobierz.ps1`), które doprowadzi każdy plik
do zgodności z dotychczasowymi wymaganiami (H.264 Main/yuv420p + AAC + MP4)
oraz ograniczy wysokość obrazu do 720 px.

## Zakres

**W zakresie:**
- Rozszerzenie `kodeki.ps1` o opcjonalny limit wysokości (`-MaxHeight`).
- Przetwarzanie wszystkich plików multimedialnych w zadanym folderze
  (`.mp4`, `.m4v`, `.mkv`, `.webm`, `.mov`, `.avi`), z `-Recurse` opcjonalnie.
- Skalowanie tylko w dół, z zachowaniem proporcji: `scale=-2:<MaxHeight>`
  (3840×2160 → 1280×720, pion 1080×1920 → parzysta szerokość ≈405, np. 404 lub
  406, × 720). Docelowa wysokość zaokrąglana w dół do parzystej.
- Dry-run domyślnie, `-Apply` konwertuje, `-KeepOriginal`, weryfikacja `ffprobe`
  przed podmianą, log CSV (`-LogPath`).

**Poza zakresem:**
- Zmiany w `pobierz.ps1`, `transkrypcje.ps1`, `nazwy.ps1`.
- Skalowanie w górę i zmiana proporcji kadru.
- Automatyczne uruchamianie po pobraniu.

## Ograniczenia

- PowerShell 5.1, kod i komunikaty w `kodeki.ps1` po ASCII.
- Ścieżki względem skryptu; wymagane `ffmpeg` i `ffprobe` w `PATH`.
- Nie wolno ruszać oryginałów bez `-Apply` ani usuwać `downloads/`.

## Podejście

Rozważane:
- **A (wybrane):** rozszerzyć `kodeki.ps1` o `-MaxHeight` w
  `ConvertTo-CompatibleMedia` i `Repair-MediaCodecs`. Bez parametru zachowanie
  identyczne jak dziś, więc `pobierz.ps1` się nie zmienia.
- **B (odrzucone):** osobny skrypt `rozdzielczosc.ps1` — wymagałby wydzielenia
  wspólnego transkodowania albo dublowania logiki ffmpeg/weryfikacji/podmiany.

## Projekt

### `ConvertTo-CompatibleMedia -Path ... [-MaxHeight <int>]`
- `-MaxHeight 0` (domyślnie) = brak limitu, zachowanie jak dotychczas.
- Plik jest pomijany (`SKIP`), gdy jest zgodny kodekowo **i** (brak limitu lub
  `Height <= MaxHeight`).
- Gdy trzeba skalować: `-vf scale=-2:<parzysty MaxHeight>`; w przeciwnym razie
  dotychczasowe `scale=trunc(iw/2)*2:trunc(ih/2)*2`.
- Weryfikacja wyniku: zgodny kodekowo **i** wysokość ≤ `MaxHeight`.
- Pozostałe parametry bez zmian: H.264 Main, yuv420p, CRF 20, preset fast,
  AAC 192k (lub `copy` gdy już AAC), MP4 z `+faststart`.

### `Repair-MediaCodecs -Path ... [-MaxHeight <int>]`
- Plik kwalifikuje się do konwersji, gdy jest niezgodny kodekowo **lub**
  (limit ustawiony i `Height > MaxHeight`).
- W dry-run i wyniku powód rozszerzany o `wysokosc=N>M`, gdy to wysokość
  decyduje (lub współdecyduje).
- Parametr przekazywany do `ConvertTo-CompatibleMedia`; log i pozostałe
  przełączniki bez zmian (dodatkowo kolumny wysokości w logu).

### Dokumentacja
- README: sekcja o redukcji rozdzielczości z przykładem użycia i informacją,
  że pliki ≤720 i zgodne są pomijane.

## Weryfikacja

- Test na krótkim wygenerowanym klipie 1080p w katalogu `_test-720`:
  dry-run pokazuje plik do naprawy, `-Apply` daje 720p H.264/AAC/MP4, plik
  zgodny i ≤720 jest pomijany, `.staging`/pliki tymczasowe posprzątane.
- `_test-720` usunięty po teście.
- Brak zmian w działaniu `Repair-MediaCodecs` bez `-MaxHeight`.
