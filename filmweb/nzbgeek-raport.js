// Etap 3: laczy wyniki przegladarki (nzbgeek-jezyki.json) z danymi API (nzbgeek-kandydaci.json)
// i generuje raport do wglądu: nzbgeek-raport.csv + nzbgeek-raport.md
// Uzycie: node filmweb/nzbgeek-raport.js [jezyki.json] [kandydaci.json] [baza-raportu]
const fs = require("fs");
const path = require("path");

function readJson(p) {
  return JSON.parse(fs.readFileSync(p, "utf8").replace(/^\uFEFF/, ""));
}

const DIACR = { "ą": "a", "ć": "c", "ę": "e", "ł": "l", "ń": "n", "ó": "o", "ś": "s", "ź": "z", "ż": "z" };
function ascii(s) {
  return String(s).replace(/[ąćęłńóśźż]/g, ch => DIACR[ch] || ch);
}
// slowa z nazwy wydania / zapytania (do precyzyjnego dopasowania tytulow krotkich typu "SOR")
function words(s) {
  return ascii(s).toLowerCase().split(/[^a-z0-9]+/).filter(w => w.length >= 2);
}

const JEZYKI_PATH = path.resolve(__dirname, process.argv[2] || "nzbgeek-jezyki.json");
const KANDYDACI_PATH = path.resolve(__dirname, process.argv[3] || "nzbgeek-kandydaci.json");
const RAPORT_BASE = path.resolve(__dirname, process.argv[4] || "nzbgeek-raport");
const jezyki = readJson(JEZYKI_PATH);
const kandydaci = readJson(KANDYDACI_PATH);

// indeks API po nazwie wydania (do wzbogacenia o kategorie)
const apiByName = new Map();
for (const t of kandydaci) {
  for (const r of t.results) apiByName.set(r.name, r);
}

function fmtRating(n) {
  return n == null ? "" : (Math.round(n * 10) / 10).toFixed(1).replace(".", ",");
}

// sort: kolejna z filtr-78 (malejaca ocena) - jezyki sa zapisane w tej kolejnosci
const rowsCsv = ["Tytul;Typ;Rok;Ocena;LiczbaOcen;Wydanie;Rozmiar;Data;Kategoria;JezykiAudio"];
const md = [];
md.push("# Wyniki NZBGeek — tytuły z polską ścieżką dźwiękową");
md.push("");
md.push("Wygenerowano: " + new Date().toISOString().slice(0, 16).replace("T", " "));
md.push("");

let titlesWithHits = 0;
let totalReleases = 0;

for (const t of jezyki) {
  const type = t.type === "serial" ? "serial" : "film";
  // wyszukiwarka site'u dopasowuje substringem ("SOR" -> "Scissors"), wiec
  // wymagamy, by wszystkie wyrazy zapytania byly calymi wyrazami nazwy wydania
  const qWords = words(t.query || t.titlePl);
  const rels = (t.releases || []).filter(r => {
    const rw = new Set(words(r.name));
    return qWords.every(w => rw.has(w));
  }).map(r => {
    const api = apiByName.get(r.name) || {};
    const d = new Date(r.date || api.date || "");
    return Object.assign({}, r, {
      iso: isNaN(d) ? "" : d.toISOString().slice(0, 10),
      size: r.size || (api.size ? (api.size / 1e9).toFixed(2) + " GB" : ""),
      cat: api.category || ""
    });
  }).sort((a, b) => b.iso.localeCompare(a.iso));
  if (rels.length > 0) titlesWithHits++;
  totalReleases += rels.length;

  md.push("## " + t.titlePl + " (" + t.year + ", " + type + ", ocena " + fmtRating(t.rating) + (t.ratingCount ? ", " + t.ratingCount + " ocen" : "") + ")");
  md.push("");
  if (rels.length === 0) {
    md.push("Brak wydań z polską ścieżką dźwiękową (zapytanie: `" + t.query + "`).");
    md.push("");
    rowsCsv.push([t.titlePl, type, t.year, fmtRating(t.rating), t.ratingCount || "", "", "", "", "", ""].map(c => String(c).replace(/;/g, ",")).join(";"));
    continue;
  }
  md.push("Znaleziono: " + rels.length + (rels.length === 1 ? " wydanie" : rels.length < 5 ? " wydania" : " wydań") + ".");
  md.push("");
  md.push("| Wydanie | Rozmiar | Data | Kategoria | Języki audio |");
  md.push("|---|---|---|---|---|");
  for (const r of rels) {
    const langs = (r.langs || []).join(", ");
    md.push("| " + r.name.replace(/\|/g, "\\|") + " | " + r.size + " | " + r.iso + " | " + r.cat + " | " + langs + " |");
    rowsCsv.push([t.titlePl, type, t.year, fmtRating(t.rating), t.ratingCount || "", r.name, r.size, r.iso, r.cat, langs].map(c => String(c).replace(/;/g, ",")).join(";"));
  }
  md.push("");
}

// podsumowanie na gorze
const summary = [
  "Tytuly z wynikami: " + titlesWithHits + "/" + jezyki.length,
  "Wydania lacznie: " + totalReleases,
  "Kazde wydanie musi zawierac wszystkie wyrazy tytulow jako cale wyrazy (filtr przeciw substringom, np. \"SOR\" -> \"Scissors\").",
  ""
];
md.splice(3, 0, summary.join("\n").trim(), "");

// CSV z BOM (jak filmy-seriale.csv)
fs.writeFileSync(RAPORT_BASE + ".csv", "\uFEFF" + rowsCsv.join("\r\n"), "utf8");
fs.writeFileSync(RAPORT_BASE + ".md", md.join("\n"), "utf8");
console.log("OK: " + titlesWithHits + "/" + jezyki.length + " tytulow ma wyniki, " + totalReleases + " wydania lacznie");