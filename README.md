# yt

Zestaw narzędzi do pobierania filmów i playlist z YouTube na dysk lokalny.
Głównym celem jest **maksymalna zgodność odtwarzania** ze starszymi telewizorami
(720p, H.264 + AAC w kontenerze MP4), a nie najwyższa możliwa jakość.

Repozytorium powstało jako ręczna kopia z innego projektu, dlatego zawiera tylko
skrypt, konfigurację i listy adresów — cała pobrana zawartość (`downloads/`)
pozostaje lokalna i jest ignorowana przez git.

## Wymagania

| Element | Wersja / uwagi |
| --- | --- |
| System | Windows (PowerShell 5.1+ lub 7) oraz Linux/macOS (`pwsh` 7) |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) | `yt-dlp.exe` (Windows) lub `yt-dlp` (Linux/macOS) w katalogu głównym repo albo w `PATH` |
| [ffmpeg](https://ffmpeg.org/) | wymagany do scalania strumieni video+audio; `ffmpeg` i `ffprobe` muszą być w `PATH` |
| Node.js | wymagany przez yt-dlp do rozwiązywania wyzwań JS (`--js-runtimes node`) |

## Szybki start

1. Wrzuć `yt-dlp.exe` (Windows) lub `yt-dlp` (Linux/macOS) do katalogu głównego projektu.
2. Uzupełnij `yt-list.txt` adresami (jeden URL na linię, `#` rozpoczyna komentarz).
3. Uruchom:

```powershell
.\pobierz.ps1
# lub z własną listą:
.\pobierz.ps1 yt-list2.txt
# z limitem 10 GB przyrostu:
.\pobierz.ps1 yt-list2.txt -MaxTotalGB 10
# bez normalizacji nazw (oryginalne tytuły z YouTube):
.\pobierz.ps1 yt-list2.txt -BezZmian
# sprawdź i napraw kodeki także w plikach pobranych wcześniej:
.\pobierz.ps1 yt-list2.txt -PelnySkanKodekow
```

Pliki trafią do `downloads\`. Po zakończeniu zawartość listy jest dopisywana do
pliku `*-DONE.txt`, a oryginalna lista jest usuwana (żeby nie pobierać jej ponownie).

## Jak działa `pobierz.ps1`

- **Format obrazu:** preferencja `720p` → maksimum dostępne w H.264
  (`-S +res:720,vcodec:h264,acodec:aac`).
- **Kodek:** H.264 + AAC stereo, kontener MP4 (`--merge-output-format mp4`,
  `--remux-video mp4`). Format jest **wymuszany filtrem** `vcodec^=avc1` /
  `acodec^=mp4a`, więc nie trafi się VP9/AV1 ani Opus — nawet jeśli YouTube
  oferuje wyższą rozdzielczość tylko w nowszym kodeku. Dla starych TV ważniejsza
  jest zgodność niż rozdzielczość.
- **Limit rozmiaru:** opcjonalny `-MaxTotalGB N` mierzy przyrost względem stanu
  sprzed uruchomienia i przerywa przed kolejnym plikiem po osiągnięciu limitu.
  Nieprzetworzone URL-e zostają w pliku listy (nie trafiają do `-DONE`).
- **Playlisty:** każda playlista ląduje w osobnym katalogu, pliki mają numer
  trzycyfrowy z przodu: `downloads\<tytuł playlisty>\001 - <tytuł>.mp4`.
- **Pojedyncze filmy:** `downloads\<tytuł>.mp4`.
- **Duplikaty:** playlista korzysta z `--download-archive` w
  `downloads\.archives\<ID_playlisty>.txt`, więc ponowne uruchomienie pomija
  już pobrane pozycje.
- **Dławienie przez YouTube:** gdy pierwsza próba dla pojedynczego filmu
  się nie uda, skrypt ponawia pobieranie w wariancie HLS (m3u8), który zwykle
  omija throttling. Dla playlist drugi przebieg jest wyłączony
  (zmienna `$HlsFallbackForPlaylists` na górze skryptu).
- **Odporność:** `--continue`, 20 prób, 20 prób fragmentów, timeout gniazda 60 s.
- **Porządki:** usuwa osierocone pliki `.part`, gdy finalny `.mp4` już istnieje,
  i wypisuje podsumowanie (sukces/błędy, liczba MP4, rozmiar w GB).
- **Nazwy plików:** po pobraniu nazwy są normalizowane do czystego ASCII
  (`nazwy.ps1`): polskie znaki są transliterowane, emoji i symbole usuwane,
  separatory ujednolicone, długość ograniczona do 110 znaków (bez rozszerzenia).
  Dzięki temu pliki są widoczne na starych odtwarzaczach DVD/Blu-ray,
  telewizorach z USB i udziałach DLNA/SMB. Mapowanie zmian trafia do
  `downloads\.archives\rename-*.csv`, więc każdą zmianę można cofnąć.
  Wyłączenie: `-BezZmian`.

  Przykład: `164 - Tiësto - Una Velita ｜ Extended Remix.mp4`
  → `164 - Tiesto - Una Velita - Extended Remix.mp4`.
- **Konwersja na mini2:** `konwertuj-mini2.ps1` + `worker-mini2.ps1` zlecają
  konwersję plików przez kolejkę na udziale `V:\_konwersja` (wynik wraca obok
  oryginału, oryginał zostaje). Szczegóły: [`docs/mini2-konwersja.md`](docs/mini2-konwersja.md).
- **Kontrola kodeków:** po pobraniu każdy nowy plik jest sprawdzany `ffprobe`.
  Jeśli obraz nie jest H.264 (`yuv420p`) albo dźwięk nie jest AAC, plik jest
  transkodowany `ffmpeg`-em do zgodnego MP4 (H.264 Main, CRF 20). Wynik jest
  weryfikowany przed podmianą — przy błędzie oryginał zostaje nietknięty.
  Domyślnie sprawdzane są tylko pliki z bieżącego uruchomienia; pełny skan
  włącza `-PelnySkanKodekow`, a wyłącza `-BezKodekow`.
  Log: `downloads\.archives\kodeki-*.csv`.

### Naprawa kodeków w istniejącej bibliotece

`kodeki.ps1` można użyć samodzielnie — bez pobierania czegokolwiek:

```powershell
. .\kodeki.ps1
Repair-MediaCodecs -Path downloads -Recurse                 # tylko raport
Repair-MediaCodecs -Path downloads -Recurse -Apply          # transkoduje, oryginał zostaje jako .orig
Repair-MediaCodecs -Path downloads -Recurse -Apply -KeepOriginal:$false  # usuwa oryginał po sukcesie
```

Transkodowanie dotyczy plików, które nie są H.264/AAC/MP4 (np. VP9/AV1),
mają kilka ścieżek audio/napisów albo przekraczają limit wysokości. Jeśli
w pliku jest kilka ścieżek dźwiękowych, do wyniku trafia pierwsza polska
ścieżka audio (gdy jest ich więcej, też pierwsza polska); gdy nie ma żadnej
polskiej — pierwsza ścieżka audio. Wynik zawsze ma jedną ścieżkę wideo, jedną
audio i co najwyżej jedną tekstową ścieżkę napisów (pierwsza polska, inaczej
pierwsza; napisy bitmapowe są pomijane).
Wynik dostaje w nazwie skrót ustawień, np.
`film_h264-l4.0-crf21-slow-720p-aac.mp4` (kodek, poziom H.264, CRF, preset,
limit wysokości i audio; przy `-MaxHeight 0` człon wysokości jest pomijany).
Oryginał jest usuwany dopiero po pomyślnej weryfikacji wyniku.

### Redukcja rozdzielczości do 720p

Domyślny limit `-MaxHeight 720` redukuje materiały 2160p/1080p do wysokości
≤ 720 px z zachowaniem proporcji — razem z wymogiem H.264/AAC/MP4. Przydaje się,
gdy biblioteka zawiera pliki zgodne kodekowo, ale zbyt wysokie dla starszego
telewizora.

```powershell
. .\kodeki.ps1
Repair-MediaCodecs -Path downloads -Recurse                 # podgląd (limit 720)
Repair-MediaCodecs -Path downloads -Recurse -Apply          # konwersja (limit 720)
Repair-MediaCodecs -Path downloads -Recurse -MaxHeight 0    # bez limitu wysokości
```

Pliki zgodne kodekowo i o wysokości ≤ 720 px są pomijane. Bez `-Apply` skrypt
tylko raportuje. Dźwięk jest zawsze AAC (kopiowany, gdy już jest AAC; inaczej
AAC 192 kbps stereo). Skalowanie działa tylko w dół (materiałów niższych niż
limit nie powiększa) i obejmuje również filmy pionowe (wysokość ≤ 720 px,
szerokość proporcjonalna). Nazwa wyniku zawiera sufiks ustawień
(np. `_h264-l4.0-crf21-slow-720p-aac`). Oryginał jest domyślnie zostawiany jako
`.orig` (`-KeepOriginal:$false` usuwa go po sukcesie); pliki `.orig.*` są
pomijane przy kolejnych skanach folderu. `-LogPath` zapisuje CSV z kolumnami
`OldHeight`/`NewHeight`.

### Weryfikacja zgodności (profil starego telewizora)

Funkcja `Test-OldTvProfile` sprawdza pojedynczy plik albo cały katalog
z podkatalogami (pomija `*.orig.*`, `.archives`, `.staging`). Zwraca obiekty
z polami `Compatible`, `Issues`/`Reason` oraz szczegółami strumieni:

```powershell
. .\kodeki.ps1
Test-OldTvProfile -Path 'film.mp4' | Format-List
Test-OldTvProfile -Path 'downloads' | Format-Table Name,Compatible,Issues
Test-OldTvProfile -Path 'downloads' -MaxHeight 1080   # inny limit wysokości
```

Profil „starego telewizora”: kontener MP4; jeden strumień wideo H.264
(dowolny profil), poziom ≤ 4.0, `yuv420p` (lub `yuvj420p`), wysokość ≤ 720 px;
jedna ścieżka audio AAC (mono/stereo); maksymalnie jedna tekstowa ścieżka
napisów (`mov_text`). Brak audio jest zgłaszany jako niezgodność. Profil
kodowania (Main/High) nie jest wymagany — wpływa na rozmiar i jakość, nie na
kompatybilność; konwersja nadal tworzy H.264 Main.

## Struktura projektu

```
yt/
├─ pobierz.ps1          # główny skrypt pobierający filmy
├─ transkrypcje.ps1     # pobieranie transkrypcji (napisy -> TXT)
├─ nazwy.ps1            # normalizacja nazw plików do czystego ASCII
├─ kodeki.ps1           # kontrola kodeków i transkodowanie do H.264 + AAC
├─ yt-dlp.exe           # binarka yt-dlp (ignorowana przez git)
├─ yt-list.txt          # domyślna kolejka URL-i filmów (ignorowana przez git)
├─ transkrypcje-list.txt # kolejka URL-i do transkrypcji (ignorowana przez git)
├─ yt-list2-DONE.txt    # historia już przetworzonej listy (ignorowana przez git)
├─ TODO.txt, TODO2.txt # notatki/zlecenia lokalne (ignorowane przez git)
├─ opencode.jsonc       # projektowe nadpisanie modelu (reszta w ~/.config/opencode)
├─ AGENTS.md            # wskazówki dla agentów AI pracujących w repo
├─ README.md
├─ docs/
│  └─ Qullamaggie-strategia.md  # synteza strategii z transkrypcji
├─ downloads/           # pobrane media, ~65 GB (ignorowane przez git)
│  ├─ .archives/        # archiwa yt-dlp (lista pobranych pozycji playlist)
│  └─ <playlista>/      # katalogi playlist
└─ transkrypcje/        # transkrypcje TXT (lokalne, ignorowane przez git)
   ├─ .archives/        # indeks ID pobranych transkrypcji (ignorowany)
   ├─ .staging/         # pliki tymczasowe VTT/JSON (ignorowany)
   └─ Qullamaggie/      # 443 transkrypcje kanału (~12 MB)
```

## Format listy URL

```text
# Modern Talking - Brother Louie
https://www.youtube.com/watch?v=K5DALXwOe0s

# playlista
https://www.youtube.com/watch?v=...&list=PL...
```

Puste linie i linie zaczynające się od `#` są pomijane.

## Transkrypcje

Drugi skrypt, `transkrypcje.ps1`, pobiera napisy (ręczne lub automatyczne)
i zapisuje je jako czysty tekst. Nie wymaga Pythona ani klucza API — korzysta
z tego samego `yt-dlp.exe`.

Syntetyczne opracowanie strategii Qullamaggie na podstawie wszystkich 443
transkrypcji (2017–2023) znajduje się w
[`docs/Qullamaggie-strategia.md`](docs/Qullamaggie-strategia.md).

```powershell
.\transkrypcje.ps1                                   # domyślnie transkrypcje-list.txt
.\transkrypcje.ps1 transkrypcje-list2.txt
.\transkrypcje.ps1 lista.txt -Lang pl -OutDir transkrypcje
.\transkrypcje.ps1 lista.txt -Limit 10 -Sleep 5      # test / ograniczenie
```

Lista URL ma ten sam format co `yt-list.txt` (jedna linia = jeden URL,
`#` to komentarz). Obsługiwane są pojedyncze filmy, playlisty i kanały
(URL kanału pobiera wszystkie filmy z zakładki uploads).

### Jak to działa

1. `yt-dlp --flat-playlist --print` zbiera same ID filmów (tanio, bez metadanych).
2. ID już obecne w indeksie są pomijane.
3. Dla pozostałych `yt-dlp` pobiera napisy `--sub-langs` (domyślnie `en`)
   oraz `info.json` do `transkrypcje/.staging/`.
4. Skrypt czyści VTT (znaczniki czasu, tagi, duplikaty linii), skleja tekst
   i zapisuje plik z nagłówkiem `Title` / `URL` / `Published`.
5. Pliki tymczasowe są usuwane.

Wynik:

```text
transkrypcje\<kanał>\RRRR-MM-DD - <tytuł>.txt
```

Nazwy katalogów i plików są normalizowane do ASCII tak samo jak w `pobierz.ps1`
(transliteracja, bez emoji). Indeks wznawiania czyta nagłówek `URL:`, więc
zmiana nazwy pliku nie powoduje ponownego pobierania.

Zawartość pliku:

```text
Title: Market mechanics, setups and more
URL: https://www.youtube.com/watch?v=...
Published: 2023-06-09
Language: en
------------------------------------------------------------

<tekst transkrypcji w jednej linii>
```

Pole `Language:` zawiera kod języka faktycznie pobranych napisów (np. `pl`,
`en`, `ru`, `zh-Hans`).

### Wznawianie i duplikaty

- Indeks `transkrypcje/.archives/subtitles.txt` jest **odtwarzany przy każdym
  uruchomieniu** z nagłówków istniejących plików TXT. Usunięcie pliku powoduje,
  że zostanie pobrany ponownie; przeniesione transkrypcje nie są dublowane.
- Jeśli plik o tej samej dacie i tytule już istnieje, ale nie ma w nagłówku URL
  (stary format `vtt_to_txt.py`), skrypt uzupełnia nagłówek zamiast tworzyć kopię.
- Przy kolizji różnych filmów o tym samym dniu i tytule dodawany jest sufiks
  ` [video_id]`.
- Filmy bez napisów są raportowane jako `NOSUBS` i nie trafiają do indeksu,
  więc można je ponowić później.

### Przeniesione transkrypcje

Katalog `transkrypcje/Qullamaggie/` zawiera 443 transkrypcje (ok. 12 MB)
przeniesione ze starego projektu `Youtube_transcripts` (kanał Qullamaggie,
lata 2017–2023). Pliki są w formacie opisanym wyżej. Cały katalog
`transkrypcje/` jest trzymany wyłącznie lokalnie i ignorowany przez git
(pełne transkrypcje mogą podlegać prawom autorskim).

## Silnik MCP YouTube (opcjonalnie)

W sąsiednim katalogu `Youtube_transcripts/youtube-mcp/` znajduje się serwer
[MCP](https://modelcontextprotocol.io/) (`youtube_server.py`) udostępniający
agentom AI dwa narzędzia:

- `search_youtube_videos` — wyszukiwanie filmów przez YouTube Data API v3
  (wymaga `YOUTUBE_API_KEY`),
- `get_youtube_transcript` — pobranie transkrypcji pojedynczego filmu
  (biblioteka `youtube-transcript-api`).

Konfiguracja w `opencode.jsonc` nie zawiera już serwera MCP YouTube — projekt
ogranicza się do nadpisania modelu. Aby użyć tego serwera, dodaj wpis w globalnym
`~/.config/opencode/opencode.jsonc`. To narzędzie działa „ad hoc” w rozmowie z
agentem; masowe pobieranie transkrypcji realizuje `transkrypcje.ps1`. Sam katalog
`youtube-mcp` nie jest częścią tego repozytorium i nie jest potrzebny do działania
obu skryptów.

Katalog `youtube-mcp` zajmuje ok. 250 MB, bo prawie całą objętość stanowi
`.venv` (zależności: FastMCP, google-api-python-client, youtube-transcript-api
oraz `yt-dlp`). Największy element to `googleapiclient/discovery_cache/documents`
(~90 MB statycznych schematów API Google). To **nie jest** pełna dystrybucja
Pythona: venv zawiera tylko `site-packages` i małe `python.exe`/`pythonw.exe`,
a korzysta z bazowej instalacji Python 3.12 wskazanej w `pyvenv.cfg`
(`C:\Users\daniel\AppData\Local\Programs\Python\Python312`). Przeniesienie
katalogu na inną maszynę wymaga odtworzenia venv lub zainstalowania Pythona
w tej samej lokalizacji.

## Konfiguracja OpenCode

Projektowy `opencode.jsonc` ogranicza się do nadpisania modelu:

```jsonc
{
  "model": "deepseek/deepseek-flash"
}
```

Provider LM Studio, lista modeli oraz MCP są w globalnym
`~/.config/opencode/opencode.jsonc`. Dzięki temu projekt nie duplikuje
konfiguracji providera ani serwerów MCP.

## Uwagi

- Pobieraj tylko treści, do których masz prawa lub które są legalnie dostępne.
- Katalog `downloads/` potrafi mieć dziesiątki GB — nie trafia do repozytorium.
- `yt-dlp` jest często aktualizowany; przy błędach pobierania najpierw
  zaktualizuj `yt-dlp.exe`.
