// Mikroserwer dla etapu 2: przeglada nie ma dostepu do plikow, wiec:
//  GET  /kandydaci.json -> udostepnia nzbgeek-kandydaci.json
//  POST /wyniki         -> zapisuje nzbgeek-jezyki.json
// Uruchomic PRZED skryptem przegladarkowym:
//   node filmweb/nzbgeek-serwer.js [port] [kandydaci.json] [jezyki.json]
const http = require("http");
const fs = require("fs");
const path = require("path");

const PORT = Number(process.argv[2] || 8765);
const CAND = path.resolve(__dirname, process.argv[3] || "nzbgeek-kandydaci.json");
const RES = path.resolve(__dirname, process.argv[4] || "nzbgeek-jezyki.json");

http.createServer((req, res) => {
  res.setHeader("Access-Control-Allow-Origin", "*");
  if (req.method === "GET" && req.url === "/kandydaci.json") {
    try {
      res.setHeader("Content-Type", "application/json; charset=utf-8");
      res.end(fs.readFileSync(CAND));
    } catch (e) {
      res.statusCode = 500;
      res.end(JSON.stringify({ error: e.message }));
    }
  } else if (req.method === "GET" && req.url === "/wyniki") {
    try {
      res.setHeader("Content-Type", "application/json; charset=utf-8");
      res.end(fs.existsSync(RES) ? fs.readFileSync(RES) : "[]");
    } catch (e) {
      res.statusCode = 500;
      res.end(JSON.stringify({ error: e.message }));
    }
  } else if (req.method === "POST" && req.url === "/wyniki") {
    let body = "";
    req.on("data", c => (body += c));
    req.on("end", () => {
      try {
        JSON.parse(body); // walidacja
        fs.writeFileSync(RES, body);
        res.end("OK:" + body.length);
      } catch (e) {
        res.statusCode = 400;
        res.end("BLAD: " + e.message);
      }
    });
  } else {
    res.end("ok");
  }
}).listen(PORT, "127.0.0.1", () => {
  console.log("serwer dziala na http://127.0.0.1:" + PORT);
});