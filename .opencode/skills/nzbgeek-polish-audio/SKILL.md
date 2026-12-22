---
name: nzbgeek-polish-audio
description: Use when looking up a filtered list of Filmweb titles (filtr-*.json) on NZBGeek, detecting releases with Polish audio via a logged-in browser session, and generating the joined report CSV/Markdown or further filtering releases by 720p and H.264.
---

# NZBGeek — wyszukiwanie wydań z polskim audio

Etap 2 całego flow (etap 1: skill `filmweb-scrape`). Wejście:
`filmweb/filtr-<N>.json` z listą tytułów. Wyjście: raport
`filmweb/nzbgeek-raport.csv` + `.md` z wydaniami mającymi polską ścieżkę
audio.

## Pliki

| Plik | Rola |
|---|---|
| `filmweb/nzbgeek-szukaj.js` | Etap 1: API NZBGeek → `nzbgeek-kandydaci.json` |
| `filmweb/nzbgeek-serwer.js` | Etap 2: mikroserwer HTTP (port 8765) łączący przeglądarkę z plikami |
| `filmweb/nzbgeek-kandydaci.json` | Kandydaci z API (każde wydanie ma `guid`/`page`) |
| `filmweb/nzbgeek-jezyki.json` | Wynik z przeglądarki: wydania + `langs` (języki audio) |
| `filmweb/nzbgeek-raport.js` | Etap 3: łączenie plików → raport CSV/MD |

## Etap 1 — Wyszukanie kandydatów przez API

```powershell
$env:NZBGEEK_API_KEY = "..."   # opcjonalnie; skrypt ma fallback, ale lepiej podać własny klucz
node filmweb/nzbgeek-szukaj.js filtr-26.json nzbgeek-kandydaci-26.json nzbgeek-szukaj-26.log
```

Argumenty są opcjonalne (domyślnie `filtr-78.json`, `nzbgeek-kandydaci.json`,
`nzbgeek-szukaj.log`). Dzięki nim kolejne listy nie nadpisują poprzedniego
przebiegu.

- Endpoint: `https://api.nzbgeek.info/api?t=search&q=<query>&cat=<cat>&limit=50&apikey=<key>`.
- Kategoria: `5000` dla seriali, `2000` dla filmów.
- `query` to tytuł polski zamieniony na ASCII (bez diakrytyków); jeśli 0
  wyników, skrypt ponawia z tytułem oryginalnym.
- Tempo: `DELAY_MS = 700` ms między tytułami; nie zmniejszaj — API ma limity.
- Wynik: `nzbgeek-kandydaci.json` (tablica: metadane tytułu + `results[]` z
  `name`, `page` = URL `geekseek.php?guid=<hash>`, `date`, `size` w bajtach,
  `category`). Log: `nzbgeek-szukaj.log`.
- Każde wydanie pojedynczo zapisuje się po tytule, więc przerwanie nie gubi
  już pobranych wyników (ale skrypt startuje od początku listy).
- **Ograniczenia wyszukiwarki API** (sprawdzone na `filtr-26.json`):
  - API dopasowuje luźno/podstringowo, a `limit=50` zwraca najnowsze wyniki;
    krótkie tytuły (np. `Kos`) mają tysiące trafień i właściwe wydanie może
    wypaść poza limit. Nie wyciągaj wniosku „brak” tylko z 0 wyników —
    sprawdź też tytuł angielski.
  - Fallback na `titleOrig` nie pomoże, gdy oryginalny tytuł nie jest
    angielski (np. `Pigen med nålen` → scenowe wydania są jako
    `The Girl with the Needle`). Dla takich tytułów dorzuć ręcznie zapytanie
    o angielski tytuł i sprawdź audio.
  - Raport filtruje tylko wyrazy tytułu, **nie sprawdza roku** — np. `Lalka`
    (2026) dopasuje `Lalka.1968...`. Zawsze weryfikuj rok w nazwie wydania
    i nie licz wydania z innego roku.

## Etap 2 — Wykrycie polskiego audio w przeglądarce

Publiczne API nie zwraca języków audio; flagi języków widać w serwisie po
zalogowaniu. Dlatego:

1. Uruchom serwer w osobnym procesie (argumenty opcjonalne):
   ```powershell
   node filmweb/nzbgeek-serwer.js 8765 nzbgeek-kandydaci-26.json nzbgeek-jezyki-26.json
   ```
   Udostępnia on:
   - `GET http://127.0.0.1:8765/kandydaci.json` — treść pliku kandydatów,
   - `GET /wyniki` — aktualny plik wyników,
   - `POST /wyniki` — zapis nowego pliku wyników (waliduje JSON).
2. Otwórz w przeglądarce dowolną stronę `https://nzbgeek.info/...`
   (sesja nie musi być zalogowana do odczytu pola `Audio Language` ze
   strony wydania). Listę kandydatów pobierz z serwera lokalnego przez
   `execute` (`fetch("http://127.0.0.1:8765/kandydaci.json")`).
3. Dla każdego kandydata pobierz w kontekście strony NZBGeek jego stronę
   `fetch("/geekseek.php?guid=" + guid)` i wyciągnij języki audio:

   ```js
   const m = html.match(
     /<span class="overlay_text_bold">Audio Language:<\/span>[\s\S]*?<font class="overlay_text">([\s\S]*?)<\/font>/
   );
   const langs = m
     ? m[1].replace(/<[^>]+>/g, "").replace(/&amp;/g, "&")
         .split(/\s*,\s*/).map(s => s.trim()).filter(Boolean)
     : [];
   ```

   `guid` wyciągnij z `page.split("guid=")[1]`. Do wyniku wrzucaj **tylko
   wydania, których `langs` zawiera `Polish`** (to odpowiednik filtra
   `browsereleaselang=Polish`), ale zapisuj całą listę `langs` (np.
   `["English", "Polish"]`). Strony bez pola `Audio Language` lub z pustym
   polem pomijaj — nie zgaduj języka z nazwy wydania. Pobieraj partiami po
   ~30 stron, żeby `browser.evaluate` nie przekroczył limitu czasu.
   Zachowaj strukturę zgodną z istniejącym `nzbgeek-jezyki.json`:
   tablica w kolejności `filtr-*.json`, każdy wpis:

   ```json
   {
     "id": 10098719, "type": "serial",
     "titlePl": "...", "titleOrig": "...", "year": 2026,
     "rating": 8.55, "ratingCount": 8313,
     "query": "Wsrod nocnej ciszy",
     "releases": [
       {
         "name": "Wsrod.nocnej.ciszy.S01E04.1080p...H.264-playWEB",
         "guid": "0f12a24d16878c7446b645134d52a85a",
         "langs": ["Polish"],
         "size": "4.91 GB",
         "date": ""
       }
     ]
   }
   ```

   `langs` to wszystkie języki audio widoczne przy wydaniu (np.
   `["English", "Polish"]`), nie tylko Polish. Tytuły bez trafień mają
   `releases: []`. Na końcu wyślij całość przez `POST /wyniki` (body = JSON).
4. Po zakończeniu zatrzymaj serwer.

Uwaga: jeśli w `nzbgeek-jezyki.json` brakuje części kandydatów, raport po prostu
ich nie pokaże — sprawdź, czy każdy tytuł z `filtr-*.json` ma wpis (także
z pustym `releases`).

## Etap 3 — Raport

```powershell
node filmweb/nzbgeek-raport.js nzbgeek-jezyki-26.json nzbgeek-kandydaci-26.json nzbgeek-raport-26
```

Argumenty opcjonalne (domyślnie stare nazwy `nzbgeek-jezyki.json`,
`nzbgeek-kandydaci.json`, `nzbgeek-raport`). Skrypt:
- łączy `nzbgeek-jezyki.json` z `nzbgeek-kandydaci.json` po nazwie wydania
  (uzupełnia `date`, `size`, `category`),
- odrzuca fałszywe trafienia wyszukiwarki substringowej: **wszystkie wyrazy
  zapytania muszą być całymi wyrazami nazwy wydania** (np. `SOR` nie łapie
  `Scissors`),
- sortuje wydania w tytule po dacie malejąco,
- zapisuje `nzbgeek-raport.csv` (średnik, BOM) i `nzbgeek-raport.md`.

Kolumny CSV: `Tytul;Typ;Rok;Ocena;LiczbaOcen;Wydanie;Rozmiar;Data;Kategoria;JezykiAudio`.
Tytuły bez wyników też trafiają do CSV (puste pola wydania).

## Etap 4 (opcjonalnie) — filtr jakości, np. 720p + H.264

```powershell
node -e @"
const fs = require('fs');
const lines = fs.readFileSync('filmweb/nzbgeek-raport.csv', 'utf8')
  .replace(/^\uFEFF/, '').split(/\r?\n/).filter(Boolean);
const head = lines[0].split(';');
const rows = lines.slice(1).map(l => {
  const c = l.split(';'); const o = {};
  head.forEach((h, i) => o[h] = c[i] || ''); return o;
});
const hits = rows.filter(r => r.Wydanie &&
  /(^|[^a-z0-9])720p([^a-z0-9]|$)/i.test(r.Wydanie) &&
  /(h[._-]?264|x264|avc)/i.test(r.Wydanie));
const by = new Map();
for (const r of hits) {
  const k = [r.Tytul, r.Typ, r.Rok, r.Ocena].join(' | ');
  if (!by.has(k)) by.set(k, []);
  by.get(k).push(r);
}
console.log('tytuly:', by.size, 'wydania:', hits.length);
for (const [k, v] of by) {
  console.log('\n## ' + k);
  for (const r of v) console.log('  ' + r.Wydanie + ' | ' + r.Rozmiar + ' | ' + r.Data + ' | ' + r.JezykiAudio);
}
"@
```

Przy podsumowaniu zgłoś duplikaty (to samo wydanie bywa w raporcie podwójnie)
i nietypowe rozmiary (np. „sezon” mniejszy niż pojedynczy odcinek).

## Pułapki

- **BOM**: pliki JSON czytane przez Node zawsze z `replace(/^\uFEFF/, '')`.
- **Klucz API**: nie commituj własnego klucza; `NZBGEEK_API_KEY` z env.
- **Brak logowania w przeglądarce** = brak flag języków; strona wydania musi
  być widoczna w zalogowanej sesji.
- **Nie myl `langs` z napisami** — raport dotyczy ścieżki audio.
- Nazwy wydań w `nzbgeek-jezyki.json` muszą dokładnie odpowiadać nazwom z API
  (`name`), inaczej `nzbgeek-raport.js` nie znajdzie daty/kategorii.
- Nie uruchamiaj ponownie pełnego scrapera Filmweb ani 78 zapytań API, jeśli
  pliki pośrednie są aktualne — etapy są rozdzielone celowo.
