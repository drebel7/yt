---
name: filmweb-scrape
description: Use when scraping Filmweb's Polish films and series catalog into local CSV/JSON files or when filtering that saved catalog by rating, rating count, category (film/serial), genre, and year to build a shortlist for NZBGeek lookup.
---

# Filmweb Scrape i filtrowanie katalogu

## Kiedy używać

- Trzeba pobrać lub odświeżyć listę polskich filmów i seriali z Filmweb.
- Trzeba wybrać z `filmweb/filmy-seriale.json` tytuły spełniające warunki
  (ocena, liczba ocen, film/serial, gatunek, rok) i zapisać krótką listę jako
  `filmweb/filtr-<N>.json` dla etapu NZBGeek (`nzbgeek-polish-audio`).

## Pliki i skrypty

- `filmweb/scrape.js` — jedyny skrypt pobierający dane z Filmweb (Node.js,
  bez zależności zewnętrznych).
- `filmweb/filmy-seriale.json` — pełny katalog (~26 tys. rekordów), źródło
  prawdy do filtrowania (ma `id`, `type` i pełne pola).
- `filmweb/filmy-seriale.csv` — widok dla Excela (średnik, BOM UTF-8).
  Uwaga: seriale są rozbite na jeden wiersz na sezon, więc CSV nie nadaje się
  do filtrowania po unikalnych tytułach — filtruj JSON.
- `filmweb/filtr-<N>.json` — wynik filtrowania używany przez etap NZBGeek.

## Krok 1 — Pobranie katalogu

```powershell
node filmweb/scrape.js
```

Skrypt jest wznawialny: jeśli `filmy-seriale.json` istnieje, pomija rekordy
bez pola `error` i dociąga tylko brakujące. Postęp zapisuje co 100 tytułów.

Źródła (publiczne API `https://www.filmweb.pl`, bez logowania):

| Endpoint | Zastosowanie |
|---|---|
| `/api/v1/genres` | lista gatunków (id + nazwa) |
| `/api/v1/serials/search?countries=42&connective=OR&page=N` | wszystkie polskie seriale (paginacja po 10) |
| `/api/v1/films/search?countries=42&connective=OR&genres=<id>&page=N` | filmy polskie per gatunek (bez filtra gatunku API ucina do 10000 wyników, dlatego iteracja po gatunkach) |
| `/api/v1/title/<id>/info` | `title`, `originalTitle`, `year`, `otherYear`, `subType` |
| `/api/v1/film/<id>/rating` | `rate`, `count` |
| `/api/v1/serial/<id>/seasons` | sezony: `seasonNumber`, `yearStart`, `yearEnd` |

Rekord JSON ma pola: `id`, `type` (`film`/`serial`), `titlePl`, `titleOrig`,
`year`, `otherYear`, `subType`, `rating`, `ratingCount`, `genres`
(tylko filmy — dla seriali zwykle `null`), `seasons` (tylko seriale),
opcjonalnie `error`.

Nagłówki HTTP (`User-Agent`, `Accept`, `Referer`) i throttling
(`CONCURRENCY = 8`, `DELAY_MS = 50`) zostaw bez zmian, żeby nie dostać 429.

## Krok 2 — Filtrowanie wyniku

Filtruj `filmweb/filmy-seriale.json`. Warunki podaje użytkownik; typowe:

- `rating` (ocena, np. `>= 6.5`),
- `ratingCount` (liczba ocen, np. `>= 3000`),
- `type` (`film` / `serial`),
- `genres` — gatunek zawiera szukaną frazę (tylko gdy pole istnieje;
  dla seriali zwykle brak),
- `year` (rok produkcji; dla seriali to rok główny rekordu, nie sezon).

Przykład — poprzednia lista 78 tytułów (rok >= 2018, min. 3000 ocen;
ocena >= 7.5 dla 2018–2022 i >= 6.5 dla 2023+):

```powershell
node -e @"
const fs = require('fs');
const src = 'filmweb/filmy-seriale.json';
const out = 'filmweb/filtr-78.json';
const all = JSON.parse(fs.readFileSync(src, 'utf8').replace(/^\uFEFF/, ''));
const sel = all.filter(r =>
  r.ratingCount >= 3000 &&
  ((r.year >= 2023 && r.rating >= 6.5) ||
   (r.year >= 2018 && r.year <= 2022 && r.rating >= 7.5))
).sort((a, b) => b.rating - a.rating);
const slim = sel.map(r => ({
  id: r.id, type: r.type, titlePl: r.titlePl, titleOrig: r.titleOrig,
  year: r.year, rating: r.rating, ratingCount: r.ratingCount
}));
fs.writeFileSync(out, JSON.stringify(slim, null, 1), 'utf8');
console.log('zapisano', slim.length, '->', out);
"@
```

Wynik zapisuj jako tablicę obiektów z polami `id`, `type`, `titlePl`,
`titleOrig`, `year`, `rating`, `ratingCount` (można dodać `genres`).
Kolejność malejąco po `rating` jest wygodna i zachowywana potem w raporcie.

Przykład filtra z gatunkiem (tylko gdy rekord ma `genres`):

```js
const genre = 'Dokumentalny';
const hasGenre = r => String(r.genres || '').toLowerCase().includes(genre.toLowerCase());
```

Wykluczanie gatunków (np. „bez kreskówek i romansów”) — zmapuj potoczne
określenia na nazwy gatunków z Filmweb i użyj negacji; `type === 'film'`
zapewnia, że `genres` jest wypełnione:

```js
const isFilm = r => r.type === 'film';
const excludedGenres =
  /Animacja|Anime|Dla dzieci|Baśń|Romans|Komedia rom|Melodramat/i;
const withoutExcluded = r => !excludedGenres.test(r.genres || '');
// kreskówki: Animacja, Animacja dla dorosłych, Anime, Dla dzieci, Baśń
// romanse: Romans, Komedia rom., Melodramat
const sel = all.filter(r =>
  isFilm(r) && withoutExcluded(r) && r.year >= 2023 &&
  r.rating >= 6.5 && r.ratingCount >= 3000);
```

## Pułapki

- **BOM w JSON** (PowerShell): zawsze `replace(/^\uFEFF/, '')` przed `JSON.parse`.
- **CSV a JSON**: CSV ma wiersze per sezon i brak `id`; do filtrów i etapu
  NZBGeek używaj JSON.
- **Gatunki seriali**: `genres` jest `null` — warunek gatunkowy ich nie złapie;
  jeśli gatunek ma być opcjonalny, stosuj `if (r.genres)` / „jeśli jest”.
- **Polskie znaki w konsoli**: PowerShell może wyświetlać krzaki, ale pliki są
  UTF-8; nie „naprawiaj” plików przez konwersję kodowania.
- Po zapisaniu sprawdź liczbę rekordów i wypisz 3 pierwsze tytuły, żeby
  potwierdzić, że filtr zadziałał.

## Następny krok

Dla zapisanego `filmweb/filtr-<N>.json` uruchom skill `nzbgeek-polish-audio`.
