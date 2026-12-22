// Zbieranie zestawienia polskich filmow i serialow z Filmweb.
// Zrodla (publiczne API Filmweb, bez logowania):
//   /api/v1/serials/search?countries=42  - wszystkie polskie seriale
//   /api/v1/films/search?countries=42&genres=<id> - polskie filmy po gatunku
//     (bez filtra gatunku API zwraca max 10000 wynikow, wiec dzielimy po gatunkach)
//   /api/v1/title/<id>/info   - tytul, tytul oryginalny, rok, typ
//   /api/v1/film/<id>/rating  - ocena i liczba ocen
//   /api/v1/serial/<id>/seasons - sezony (rok sezonu) dla seriali
// Wynik: filmweb/filmy-seriale.csv + filmweb/filmy-seriale.json
//        (sortowanie: rok rosnaco, w obrębie roku ocena malejaco)
// Wznowienie: jesli plistek JSON istnieje, skrypt dokoncya brakujace tytuly.

const https = require("https");
const fs = require("fs");
const path = require("path");

const BASE = "https://www.filmweb.pl";
const OUT_DIR = __dirname;
const CSV_PATH = path.join(OUT_DIR, "filmy-seriale.csv");
const JSON_PATH = path.join(OUT_DIR, "filmy-seriale.json");
const CONCURRENCY = 8;
const DELAY_MS = 50; // odstep miedzy requestami (na request)

function fetchJson(url) {
  return new Promise((resolve, reject) => {
    const req = https.get(BASE + url, {
      headers: {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36",
        "Accept": "application/json",
        "Referer": BASE + "/search"
      },
      timeout: 20000
    }, (res) => {
      if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location) {
        res.resume();
        return resolve(fetchJson(res.headers.location));
      }
      let data = "";
      res.on("data", (c) => { data += c; });
      res.on("end", () => {
        try { resolve(JSON.parse(data)); }
        catch (e) { reject(new Error("Niepoprawny JSON z " + url + ": " + data.slice(0, 100))); }
      });
    });
    req.on("timeout", () => { req.destroy(new Error("timeout")); });
    req.on("error", reject);
  });
}

async function fetchJsonRetry(url, tries) {
  tries = tries || 4;
  let lastErr;
  for (let i = 0; i < tries; i++) {
    try { return await fetchJson(url); }
    catch (e) { lastErr = e; await sleep(500 * (i + 1)); }
  }
  throw lastErr;
}

function sleep(ms) { return new Promise((r) => setTimeout(r, ms)); }

// Prosta pula zadan o stalej rownoleglosci
async function pool(items, worker, concurrency) {
  const results = new Array(items.length);
  let idx = 0;
  async function runner() {
    while (true) {
      const i = idx++;
      if (i >= items.length) return;
      results[i] = await worker(items[i], i);
      await sleep(DELAY_MS);
    }
  }
  const runners = [];
  for (let c = 0; c < Math.min(concurrency, items.length); c++) runners.push(runner());
  await Promise.all(runners);
  return results;
}

async function getGenres() {
  const list = await fetchJsonRetry("/api/v1/genres");
  return list.map((g) => ({ id: g.id, name: g.name.text }));
}

// Zbiera wszystkie strony wyszukiwania (10 na strone)
async function searchAll(baseQuery) {
  const first = await fetchJsonRetry(baseQuery + "&page=1");
  const total = first.total;
  const hits = first.searchHits.slice();
  const pages = Math.ceil(total / 10);
  for (let p = 2; p <= pages; p++) {
    const j = await fetchJsonRetry(baseQuery + "&page=" + p);
    if (!j.searchHits || !j.searchHits.length) break;
    hits.push.apply(hits, j.searchHits);
  }
  return { total, hits };
}

async function main() {
  console.log("Pobieram liste gatunkow...");
  const genres = await getGenres();

  // 1. Seriale: calosc (1934 pozycje, paginate)
  console.log("Pobieram seriale...");
  const serialsRes = await searchAll("/api/v1/serials/search?countries=42&connective=OR");
  console.log("  seriali: " + serialsRes.hits.length + " (total w API: " + serialsRes.total + ")");

  // 2. Filmy: po gatunkach, ze wzgledu na limit 10000 wynikow
  console.log("Pobieram filmy po gatunkach (" + genres.length + " gatunkow)...");
  const filmMap = new Map(); // id -> Set(gatunkow)
  for (const g of genres) {
    const res = await searchAll("/api/v1/films/search?countries=42&connective=OR&genres=" + g.id);
    for (const h of res.hits) {
      if (!filmMap.has(h.id)) filmMap.set(h.id, new Set());
      filmMap.get(h.id).add(g.name);
    }
    process.stdout.write("  " + g.name + ": " + res.total + "\n");
  }
  console.log("  unikalnych filmow: " + filmMap.size);

  // 3. Wznowienie: wczytaj juz zebrane (rekordy z bledem beda powtorzone)
  const done = new Map(); // id -> record
  let failed = 0;
  if (fs.existsSync(JSON_PATH)) {
    try {
      const prev = JSON.parse(fs.readFileSync(JSON_PATH, "utf8"));
      for (const rec of prev) if (rec && rec.id && !rec.error) done.set(rec.id, rec);
      failed = prev.length - done.size;
      console.log("Wznowienie: mam juz " + done.size + " tytulow" + (failed ? ", do powtorzenia: " + failed : "") + ".");
    } catch (e) { console.log("Nie udalo sie wczytac plistku JSON (" + e.message + "), zaczynam od nowa."); }
  }

  // 4. Szczegoly: info + rating (+ sezony dla seriali)
  const tasks = [];
  for (const h of serialsRes.hits) {
    if (!done.has(h.id)) tasks.push({ id: h.id, type: "serial", genres: null });
  }
  for (const [id, gens] of filmMap) {
    if (!done.has(id)) tasks.push({ id, type: "film", genres: Array.from(gens).join(", ") });
  }
  console.log("Do pobrania szczegoly: " + tasks.length + " tytulow.");

  let processed = 0;
  const t0 = Date.now();
  await pool(tasks, async (task) => {
    const rec = { id: task.id, type: task.type, genres: task.genres };
    try {
      const info = await fetchJsonRetry("/api/v1/title/" + task.id + "/info");
      rec.titlePl = info.title;
      rec.titleOrig = info.originalTitle;
      rec.year = info.year;
      rec.otherYear = info.otherYear;
      rec.subType = info.subType;
      const rating = await fetchJsonRetry("/api/v1/film/" + task.id + "/rating");
      rec.rating = rating.rate;
      rec.ratingCount = rating.count;
      if (task.type === "serial") {
        try {
          const seasons = await fetchJsonRetry("/api/v1/serial/" + task.id + "/seasons");
          rec.seasons = (seasons || []).map((s) => ({
            season: s.seasonNumber,
            yearStart: s.yearStart,
            yearEnd: s.yearEnd
          }));
        } catch (e) { rec.seasons = []; }
      }
    } catch (e) {
      rec.error = String(e && e.message || e);
    }
    done.set(task.id, rec);
    processed++;
    if (processed % 100 === 0) {
      const elapsed = (Date.now() - t0) / 1000;
      const rate = processed / elapsed;
      const eta = ((tasks.length - processed) / rate / 60).toFixed(1);
      console.log("  postep: " + processed + "/" + tasks.length + " (" + eta + " min do konca)");
      // zapis czestosciowy na wypadek przerwania
      writeJson(Array.from(done.values()));
    }
  }, CONCURRENCY);

  writeJson(Array.from(done.values()));
  writeCsv(Array.from(done.values()));
  console.log("Gotowe. Pliki: " + CSV_PATH + ", " + JSON_PATH);
}

function sortRecords(recs) {
  return recs.slice().sort((a, b) => {
    const ya = a.year || 0, yb = b.year || 0;
    if (ya !== yb) return ya - yb;
    const ra = a.rating || 0, rb = b.rating || 0;
    return rb - ra;
  });
}

function writeJson(recs) {
  fs.writeFileSync(JSON_PATH, JSON.stringify(sortRecords(recs), null, 1), "utf8");
}

function csvEscape(v) {
  if (v === null || v === undefined) return "";
  const s = String(v);
  if (/[",;\n]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
  return s;
}

function writeCsv(recs) {
  const header = ["kategoria", "tytul_polski", "tytul_oryginalny", "rok", "ocena", "liczba_ocen", "gatunki", "sezon", "sezon_rok"];
  const lines = [header.join(";")];
  for (const r of sortRecords(recs)) {
    if (r.type === "serial" && r.seasons && r.seasons.length) {
      for (const s of r.seasons) {
        lines.push([
          "serial", csvEscape(r.titlePl), csvEscape(r.titleOrig),
          s.yearStart === s.yearEnd ? s.yearStart : s.yearStart + "-" + s.yearEnd,
          r.rating, r.ratingCount, csvEscape(r.genres),
          s.season, s.yearStart === s.yearEnd ? s.yearStart : s.yearStart + "-" + s.yearEnd
        ].join(";"));
      }
    } else {
      lines.push([
        r.type === "serial" ? "serial" : "film",
        csvEscape(r.titlePl), csvEscape(r.titleOrig), r.year,
        r.rating, r.ratingCount, csvEscape(r.genres), "", ""
      ].join(";"));
    }
  }
  // BOM dla Excela
  fs.writeFileSync(CSV_PATH, "\uFEFF" + lines.join("\r\n"), "utf8");
}

main().catch((e) => { console.error("Blad: " + (e && e.stack || e)); process.exit(1); });