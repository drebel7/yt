// Etap 1: wyszukiwanie tytulow z listy filtr-*.json przez API NZBGeek.
// Wynik: nzbgeek-kandydaci.json (kazde wydanie ma guid -> strona wydania do sprawdzenia jezyka audio).
// Uzycie: node filmweb/nzbgeek-szukaj.js [filtr.json] [kandydaci.json] [log]
const fs = require("fs");
const path = require("path");

const KEY = process.env.NZBGEEK_API_KEY || "ZiktAtnTbl7jo4Vz2GnHQ3XokurzBUpT";
const API = "https://api.nzbgeek.info/api";
const DELAY_MS = 700;      // odstep miedzy zapytaniami
const PER_QUERY = 50;      // maks. wynikow na tytul
const INPUT = path.resolve(__dirname, process.argv[2] || "filtr-78.json");
const OUT = path.resolve(__dirname, process.argv[3] || "nzbgeek-kandydaci.json");
const LOG = path.resolve(__dirname, process.argv[4] || "nzbgeek-szukaj.log");

function log(msg) {
  const line = new Date().toISOString() + " " + msg;
  console.log(line);
  fs.appendFileSync(LOG, line + "\n");
}

const MAP = {
  "ą": "a", "ć": "c", "ę": "e", "ł": "l", "ń": "n", "ó": "o", "ś": "s", "ź": "z", "ż": "z",
  "Ą": "A", "Ć": "C", "Ę": "E", "Ł": "L", "Ń": "N", "Ó": "O", "Ś": "S", "Ź": "Z", "Ż": "Z"
};
function ascii(s) {
  return String(s).replace(/[ąćęłńóśźżĄĆĘŁŃÓŚŹŻ]/g, ch => MAP[ch] || ch);
}

function decodeXml(s) {
  return s
    .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"')
    .replace(/&#(\d+);/g, (m, d) => String.fromCharCode(+d))
    .replace(/&amp;/g, "&");
}

function parseItems(xml) {
  const items = [];
  const re = /<item>([\s\S]*?)<\/item>/g;
  let m;
  while ((m = re.exec(xml))) {
    const block = m[1];
    const pick = tag => {
      const r = new RegExp("<" + tag + "(?:[^>]*)>([\\s\\S]*?)</" + tag + ">").exec(block);
      return r ? decodeXml(r[1].trim()) : "";
    };
    const enc = /<enclosure[^>]*length="(\d+)"/.exec(block);
    const cat = /<category>([^<]*)<\/category>/.exec(block);
    items.push({
      name: pick("title"),
      page: pick("guid"), // np. https://nzbgeek.info/geekseek.php?guid=<hash>
      date: pick("pubDate"),
      size: enc ? Number(enc[1]) : 0,
      category: cat ? decodeXml(cat[1]) : ""
    });
  }
  return items;
}

async function fetchWithRetry(url, tries) {
  let lastErr;
  for (let i = 0; i < tries; i++) {
    try {
      const r = await fetch(url);
      if (r.ok) return await r.text();
      lastErr = new Error("HTTP " + r.status);
    } catch (e) { lastErr = e; }
    await new Promise(res => setTimeout(res, 2000 * (i + 1)));
  }
  throw lastErr;
}

function sleep(ms) { return new Promise(r => setTimeout(r, ms)); }

async function search(q, cat) {
  const xml = await fetchWithRetry(`${API}?t=search&q=${encodeURIComponent(q)}&cat=${cat}&limit=${PER_QUERY}&apikey=${KEY}`, 3);
  return parseItems(xml);
}

function readJson(p) {
  // PowerShell pisze JSON z BOM-em - go usuwamy
  return JSON.parse(fs.readFileSync(p, "utf8").replace(/^\uFEFF/, ""));
}

async function main() {
  const titles = readJson(INPUT);
  log(`start: ${titles.length} tytulow`);
  const out = [];
  for (let i = 0; i < titles.length; i++) {
    const t = titles[i];
    const cat = t.type === "serial" ? 5000 : 2000;
    const q = ascii(t.titlePl);
    let results = [];
    let error = "";
    let usedQuery = q;
    try {
      results = await search(q, cat);
      // zapas: jesli zero wynikow, sprobuj tytulu oryginalnego
      if (results.length === 0 && t.titleOrig && ascii(t.titleOrig) !== q) {
        await sleep(DELAY_MS);
        usedQuery = ascii(t.titleOrig);
        results = await search(usedQuery, cat);
      }
    } catch (e) {
      error = e.message;
    }
    out.push({
      id: t.id, type: t.type, titlePl: t.titlePl, titleOrig: t.titleOrig,
      year: t.year, rating: t.rating, ratingCount: t.ratingCount,
      query: usedQuery, error, results
    });
    log(`[${i + 1}/${titles.length}] ${q}${usedQuery !== q ? " (zapas: " + usedQuery + ")" : ""} -> ${results.length}${error ? " BLAD: " + error : ""}`);
    fs.writeFileSync(OUT, JSON.stringify(out, null, 1));
    await sleep(DELAY_MS);
  }
  const total = out.reduce((s, t) => s + t.results.length, 0);
  log(`DONE: ${out.length} tytulow, ${total} kandydatow, zapisano ${OUT}`);
}

main().catch(e => { log("KRYTYCZNY BLAD: " + e.message); process.exit(1); });