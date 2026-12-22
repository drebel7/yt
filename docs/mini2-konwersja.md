# Konwersja na mini2 (kolejka przez `V:`)

Laptop zleca konwersję plików na mini2 przez udział SMB (`V:` → `\\mini2\Videos`,
na mini2 `/home/daniel/Videos`). Kolejka znajduje się w `V:\_konwersja`
(lokalnie na mini2: `/home/daniel/Videos/_konwersja`).

## Jak to działa

1. Laptop (`konwertuj-mini2.ps1`) sprawdza pliki `Test-OldTvProfile`; zgodne pomija.
2. Dla każdego niezgodnego pliku tworzy job w `incoming/<job>/source/`, liczy
   SHA256 i zapisuje `job.json` (opcje: CRF 21, preset slow, level 4.0, 720p).
3. Worker na mini2 (`worker-mini2.ps1`, uruchamiany timerem systemd co 30 s)
   przenosi job do `running/`, weryfikuje SHA256 źródła, uruchamia
   `ConvertTo-CompatibleMedia -KeepOriginal:$false` i odkłada wynik do
   `done/<job>/` razem z `status.json`.
4. Laptop odbiera wynik na `V:`, weryfikuje SHA256 i `Test-OldTvProfile`, kopiuje
   go `.part` → nazwa docelowa obok oryginału i sprząta `done/<job>` na V:.
5. Oryginał na laptopie nigdy nie jest zmieniany ani usuwany.

Wynik ma nazwę z sufiksem ustawień, np. `film_h264-l4.0-crf21-slow-720p-aac.mp4`.
Jednocześnie przetwarzany jest 1 plik; przy błędzie job trafia do `failed/`
(z powodem w `status.json`) i nie jest automatycznie usuwany.

## Instalacja workera na mini2

1. Skopiuj repo (albo przynajmniej `kodeki.ps1` i `worker-mini2.ps1`) na mini2,
   np. do `/home/daniel/yt`.
2. Sprawdź, że `pwsh`, `ffmpeg` i `ffprobe` są w `PATH`.
3. Zainstaluj jednostki systemd (dostosuj ścieżkę do repo w pliku `.service`,
   jeśli repo jest w innym miejscu niż `/home/daniel/yt`):

```bash
sudo cp mini2/mini2-konwersja.service mini2/mini2-konwersja.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now mini2-konwersja.timer
```

4. Sprawdź logi:

```bash
systemctl status mini2-konwersja.timer
journalctl -u mini2-konwersja -f
```

Ręczne uruchomienie jednego przebiegu (do testów):

```bash
pwsh -NoProfile -File /home/daniel/yt/worker-mini2.ps1 \
    -QueueRoot /home/daniel/Videos/_konwersja -Once
```

## Użycie na laptopie

```powershell
# podgląd planu (nic nie kopiuje)
.\konwertuj-mini2.ps1 -Path 'C:\Users\daniel\Downloads\complete\_doKonwersji' -DryRun

# właściwa konwersja całego folderu (rekurencyjnie)
.\konwertuj-mini2.ps1 -Path 'C:\Users\daniel\Downloads\complete\_doKonwersji'

# pojedynczy plik
.\konwertuj-mini2.ps1 -Path 'C:\...\film.mkv'

# zostaw joby na V: do debugowania
.\konwertuj-mini2.ps1 -Path 'C:\...' -KeepRemoteJob
```

Opcjonalne: `-ShareRoot` (domyślnie `V:\_konwersja`), `-TimeoutMinutes` (180),
`-Crf`, `-Preset`, `-Level`, `-MaxHeight`, `-Force` (nadpisz istniejący plik
docelowy), `-LogPath` (CSV z podsumowaniem), `-PollSeconds`.

## Struktura katalogu kolejki

```
V:\_konwersja\
  incoming\<job>\source\<plik>
  incoming\<job>\job.json
  running\<job>\...
  done\<job>\<wynik>.mp4 + status.json
  failed\<job>\status.json
  .worker.lock
```

## Rozwiązywanie problemów

- `Inny worker juz dziala` — trwa inna konwersja (albo pozostał proces); sprawdź
  `ps aux | grep worker-mini2`.
- `brak udzialu kolejki` — sprawdź, czy `V:` jest podmapowany i czy katalog
  `_konwersja` istnieje (skrypt tworzy go przy pierwszym użyciu).
- Job w `failed/` — powód w `failed/<job>/status.json`; ponowne uruchomienie
  skryptu laptopa ponawia taki job.
- Za mało miejsca na V: — skrypt sprawdza wolne miejsce przed uploadem; po
  sukcesie `done/` jest czyszczone (chyba że `-KeepRemoteJob`).
