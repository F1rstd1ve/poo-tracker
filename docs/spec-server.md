# Gassi-Server – Spezifikation (Etappen A und B)

Entscheidung und Begründung: [ADR 0006](adr/0006-eigener-gassi-server.md). Begriffe: [GLOSSARY.md](../GLOSSARY.md).

## Etappen

- **A – Mülleimer-Kacheln** (diese Spezifikation): OSM-Mülleimer für Deutschland, Österreich und die Schweiz als statische Kacheln auf Cloudflare; die Uhr lädt sie statt Overpass; Zustimmung „Teilen“; Datenschutzerklärung.
- **B – Geteilte Mülleimer** (Abschnitt unten): Worker + D1, Anlegen/Bestätigen/Melden, Warteschlange auf der Uhr, Hochladen bestehender eigener Mülleimer.
- **C – Admin-Seite und Store**.

## Kachelformat t1

Erzeugt von `pipeline/build_tiles.py` aus Geofabrik-Extrakten (`osmium tags-filter -R` auf `n/amenity=waste_basket`, `n/vending=excrement_bags`, `n/waste=dog_excrement`).

- **Wurzelraster** 0,4° × 0,4°: `ri = floor((lat + 90) / 0.4)`, `rj = floor((lon + 180) / 0.4)`, Schlüssel `<ri>_<rj>` (Wien-Mitte: `345_490`).
- Jede Wurzel ist ein **Quadtree**: geteilt in SW/SE/NW/NE (Ziffern 0–3), solange mehr als 400 Mülleimer drin sind, höchstens 6 Ebenen (kleinste Kachel 0,00625° ≈ 700 × 470 m).
- `t1/<ri>_<rj>/i.json` – `{"s": "<Preorder>"}`: `1` = geteilt, `0` = Kachel mit Mülleimern, `-` = leer.
- `t1/<ri>_<rj>/<pfad>.json` – `{"d": "<Hundekot-Behälter>", "g": "<Mülleimer>"}`, Pfad aus Ziffern, `r` für eine ungeteilte Wurzel. Jeder Eintrag `dlat,dlon;` in 1e-5° (≈ 1 m) ab der SW-Ecke der Kachel.
- Hundekot-Behälter: `waste` enthält `dog_excrement` oder `vending=excrement_bags`.
- `t1/meta.json` – Datum, Anzahl Mülleimer/Wurzeln/Kacheln, größte Kachel in Byte.
- Wurzeln ohne Mülleimer haben keine Dateien (404): Dort fällt die Uhr auf Overpass zurück.
- Österreich (Nov. 2026): 38.315 Mülleimer, 86 Wurzeln, 280 Kacheln, größte 4,3 KB, Aufbereitung ca. 2 s.

## Uhr (`source/TileLoader.mc`)

- Lädt jede Kachel, die ein Quadrat von ±500 m um die Position berührt, eine Anfrage nach der anderen; erneut erst nach 100 m Bewegung geprüft.
- Index und Kacheln gelten 30 Tage, „nicht abgedeckt“ 7 Tage. Eine 404 auf eine Kachel (Struktur hat sich mit dem Wochen-Update geändert) lädt den Index neu.
- Neue Daten ersetzen alle OSM-Mülleimer im Rechteck der Kachel (`Bins.mergeRect`), höchstens 4000 OSM-Mülleimer auf der Uhr.
- Fehler: Code auf der Mülleimer-Führung, neuer Versuch nach 60 s. Ohne Handy: -104.
- Ohne Zustimmung („Teilen“) wird nichts geladen; die Mülleimer-Führung zeigt „Online-Mülleimer aus“.

## Zustimmung

- Beim ersten Start einmal: *„Mülleimer online laden und eigene teilen? Dabei geht die ungefähre Position an den Gassi-Server.“*
- Änderbar am Startbildschirm mit **MENU halten** → *Online-Mülleimer*; dort auch *Datenschutz* (öffnet die Seite am Handy). In der Connect-App zusätzlich die Einstellung *Online-Mülleimer*.

## Server (`server/`)

- Cloudflare Worker nur mit statischen Dateien (`wrangler.jsonc`, `public/`): `index.html`, `datenschutz.html`, `_headers` (Cache 1 Tag), Kacheln unter `t1/` (nicht im Git).
- `.github/workflows/tiles.yml`: montags 03:17 UTC sowie bei Änderungen an `server/` oder `pipeline/`; lädt die drei Länder-Extrakte, wendet neue Migrationen an, baut die Kacheln, `wrangler deploy` – das Deployment entfällt, wenn die Migrationen scheitern (der Worker braucht das neue Schema; es läuft dann der bisherige weiter). Secrets: `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`. Der Token darf den Worker ändern und die Datenbank lesen; deshalb sind die Actions auf einen Commit festgenagelt, es werden nur GitHub-eigene Actions verwendet, und Wrangler kommt über `npm ci` aus `server/package-lock.json` (Version ändern: `server/package.json`, dann in `server/` `npm install --package-lock-only --ignore-scripts`).
- Adresse: **https://poo-tracker.kjoerg.workers.dev** (Worker `poo-tracker`, Subdomain `kjoerg`), in der App `ServerConfig.BASE`.

## Etappe B – Geteilte Mülleimer

Entschieden im Grilling vom 11.11.2026 (ADR 0006).

### Regeln

- **Gleicher Mülleimer** = gleiche Art (Mülleimer / Hundekot-Behälter) und höchstens **8 m** Abstand. Gilt auf dem Server und auf der Uhr (Duplikat-Frage beim Anlegen).
- **Anlegen:** Neu angelegt ist ein geteilter Mülleimer sofort für alle sichtbar, aber *unbestätigt*. Legt eine **andere** Kennung mit genauem GPS denselben Mülleimer an, wird er *bestätigt* (kein zweiter Eintrag) – sofern diese Kennung schon zählt (siehe *Neue Kennungen*). Ein Beitrag mit ungenauem GPS bestätigt nie, sondern wird ein eigener unbestätigter Eintrag. Dieselbe Kennung erzeugt kein Duplikat (der Server antwortet mit dem vorhandenen Eintrag); ist dieser unbestätigt, mindestens **20 Stunden** alt und das GPS genau, wird er dabei bestätigt (**Selbst bestätigen**).
- **Entsorgt** innerhalb von 8 m eines geteilten Mülleimers bestätigt ihn: den einer anderen Kennung sofort, den eigenen frühestens 20 Stunden nach dem Anlegen. OSM-Mülleimer werden nicht bestätigt.
- **Meldung** („Hier ist kein Mülleimer“): auf der eigenen Uhr sofort weg; für alle ausgeblendet nach Meldungen von **2 verschiedenen Kennungen von 2 verschiedenen IP-Adressen** (oder an verschiedenen Tagen); es zählen nur Kennungen, die schon zählen (siehe *Neue Kennungen*). Gilt für geteilte und OSM-Mülleimer (OSM-Mülleimer werden über Art und Koordinate auf 1e-5° erkannt). Ein geteilter Mülleimer wird dabei nur ausgeblendet (`hidden_at`), nicht gelöscht: 90 Tage lang von Hand wiederherstellbar, dann gelöscht. Eine einzelne Meldung wartet höchstens **180 Tage** auf die zweite; sobald ausgeblendet ist, werden die Meldungen dazu gelöscht. Ein ausgeblendeter OSM-Mülleimer kommt nach **180 Tagen** von selbst zurück ; steht dort wirklich keiner mehr, reichen wieder 2 Meldungen.
- **Bestätigen durch andere** (Anlegen oder Entsorgt) zählt nicht, wenn es am selben Tag von derselben IP-Adresse kommt wie das Anlegen – sonst könnte eine Person mit zwei Kennungen ihre eigenen Fake-Mülleimer bestätigen. Vertrauenswürdige Kennungen sind ausgenommen.
- **Neue Kennungen:** Eine Kennung zählt bei Meldungen und beim Bestätigen fremder Mülleimer erst, wenn der Server sie seit mindestens **3 Tagen** kennt (gerechnet ab dem Tag nach dem ersten Beitrag – gespeichert wird nur der Tag, Tabelle `uids`). Vorher werden ihre Meldungen gespeichert (und zählen später mit), ihre Bestätigungen bleiben ohne Wirkung. Anlegen und Selbst bestätigen gehen sofort. Grund: Kennungen kann sich jeder beliebig ausdenken. Folge: Wer das Teilen aus- und wieder einschaltet, bekommt eine neue Kennung und wartet erneut 3 Tage. Vertrauenswürdige Kennungen sind ausgenommen.
- **Vertrauenswürdige Kennungen** (Tabelle `trusted`): ihre Mülleimer sind mit genauem GPS sofort bestätigt, sie bestätigen auch eigene ohne 20-Stunden-Wartezeit. Eintragen nur von Hand: `wrangler d1 execute poo-tracker --remote --command "INSERT INTO trusted (uid, note, created) VALUES ('<Kennung>', '<Notiz>', unixepoch())"`. Schaltet der Nutzer das Teilen aus und wieder ein, bekommt die Uhr eine neue Kennung – dann neu eintragen.
- **Löschen:** eigene, noch unbestätigte Mülleimer (gleiche Kennung).
- **OSM gegen geteilt** (wöchentlicher Kachel-Bau): unbestätigter geteilter Mülleimer mit OSM-Mülleimer gleicher Art ≤ 8 m → der geteilte wird gelöscht. Bestätigter geteilter Mülleimer → der OSM-Mülleimer wird aus den Kacheln entfernt.
- **Grenzen:** höchstens 30 Anlegen und 30 Meldungen (inkl. Bestätigungen/Löschen) pro Tag (UTC) je Kennung **und** je IP-Adresse (IP nur als Hash mit Tages-Salz). **50-km-Regel:** Jedes Ereignis mit Ort (Anlegen, Meldung, Bestätigung – bei den beiden letzten zählt der Ort des Mülleimers) zu weit von der ersten Position derselben Kennung **oder derselben IP-Adresse** am selben Tag wird abgelehnt (eine neue Kennung bekommt vom selben Anschluss kein neues Gebiet). Gespeichert wird diese erste Position nur auf einem 0,1°-Raster (bis etwa 8 km daneben); deshalb gilt: bis 50 km immer erlaubt, ab etwa 66 km immer abgelehnt. Abgelehnte Beiträge bleiben auf der Uhr in der Warteschlange und werden später erneut gesendet.
- **Grenzen je Wurzel** (0,4°, je Tag (UTC), alle Kennungen zusammen; Zähler `root:<Wurzel>` in `counters`): höchstens **60 neue unbestätigte Mülleimer** (darüber `limit`, die Uhr sendet später erneut) und höchstens **10 ausgeblendete Mülleimer** (geteilte und OSM; darüber wird die Meldung gespeichert, aber erst eine spätere Meldung blendet aus). Begrenzt, was viele Kennungen und Anschlüsse zusammen an einem Ort anrichten können. Vertrauenswürdige Kennungen sind beim Anlegen ausgenommen.
- **Anfrage-Bremse:** höchstens 20 `POST` und 60 `GET` pro Minute je IP-Adresse (Cloudflare Rate Limiting, Bindings `RL_POST`/`RL_GET` in `wrangler.jsonc`, Schlüssel = IP-Hash). Darüber HTTP 429; die Uhr versucht es nach 2 Minuten erneut. Schützt das Gratis-Kontingent vor Fluten. Fehlt die Bremse oder fällt sie aus, lehnt der Server alle Anfragen mit 429 ab (lieber sichtbar kaputt als unbemerkt ungeschützt).
- **IP-Adressen** werden nie im Klartext gespeichert, nur als SHA-256 mit Tages-Salz und geheimem `IP_SALT`; bei Mülleimern und Meldungen wird der Hash nach 1 Tag gelöscht. „IP-Adresse“ heißt überall: die IPv4-Adresse, bei IPv6 das **/64-Netz** – ein Anschluss hat ein ganzes /64, alle Adressen darin sind derselbe Anschluss.
- **Aufräumen** (täglicher Cron): unbestätigte nach 6 Monaten, ausgeblendete nach 90 Tagen, ausgeblendete OSM-Mülleimer nach 180 Tagen, einzelne Meldungen nach 180 Tagen, Zähler nach 1 Tag, IP-Hashes bei Mülleimern und Meldungen nach 1 Tag, Kennungen (`uids`) 12 Monate nach dem letzten Beitrag.
- **Bewusst offen:** Eine einzelne Kennung kann ihre eigenen Mülleimer nach 20 Stunden selbst bestätigen (gewollt, siehe ADR 0006). Die IP-Bindung gilt nur am selben Tag (gewollt: zwei echte Nutzer hinter einem Anschluss sollen am nächsten Tag zählen). Mehrere Kennungen, die über Tage vorbereitet werden, bleiben möglich. Gegen solche Fälle: die Grenzen je Wurzel, Ausblenden statt Löschen und die Admin-Seite (Etappe C).
- **Nebenwirkung:** Teilen sich zwei Nutzer über ein Mobilfunknetz zufällig dieselbe IPv4-Adresse und sind am selben Tag mehr als 50 km auseinander, wird der zweite bis zum nächsten Tag abgelehnt (`far`); seine Beiträge bleiben in der Warteschlange.
- **Alarm:** Greift eine Grenze je Wurzel oder fehlt die Anfrage-Bremse, schreibt der Worker eine Logzeile mit `ALARM` (Cloudflare → Workers → poo-tracker → Logs, nach `ALARM` suchen). Eine Benachrichtigung gibt es noch nicht (Etappe C).
- Kein App-Schlüssel (das Repository ist öffentlich). Aufräumen von Unsinn über die Admin-Seite (Etappe C).

### Privatsphäre

Die öffentliche Ebene darf nicht zeigen, wer wann wo war (Prüfung vom 29.11.2026, ADR 0006). Sie enthält weder Kennung noch Zeit – aber fortlaufende Nummern, sofortige Sichtbarkeit und der Wechsel auf *bestätigt* hätten Wege, Wohngegend und Gewohnheiten verraten.

- **Zufällige Nummern:** Ein geteilter Mülleimer bekommt eine zufällige Nummer zwischen 1 000 000 und 16 777 215 (unter 2^24: bleibt auch dann exakt, wenn das Handy der Uhr JSON-Zahlen als 32-Bit-Gleitkommazahl übergibt). Die alten fortlaufenden Nummern (die höchste war 17) wurden mit Migration 0005 einmalig ersetzt und werden nie wieder vergeben; ein Beitrag mit alter Nummer trifft nichts. Die Reihenfolge in der Ebene ist damit zufällig.
- **Verzögert veröffentlichen:** Ein neuer Mülleimer erscheint erst nach einer zufälligen Wartezeit von **1 bis 3 Tagen** in der Ebene (`visible_at`), für jeden Mülleimer einzeln gewürfelt – auch für vertrauenswürdige Kennungen. Dasselbe gilt für den Wechsel auf *bestätigt* (`confirmed_at` = ab wann die Ebene ihn so zeigt; frühestens 1 bis 3 Tage nach dem Erscheinen) und für das Ausblenden (`hidden_at` bei geteilten, `visible_at` bei OSM-Mülleimern). Für den Server selbst gilt alles sofort: Ein zweiter Nutzer am selben Ort bestätigt den noch unsichtbaren Mülleimer, ein ausgeblendeter ist für Beiträge sofort weg. Die Antwort an die beitragende Uhr nennt den echten Zustand; die eigene Uhr zeigt eigene Mülleimer ohnehin sofort.
- **Vergessen beim Bestätigen:** Sobald ein Mülleimer bestätigt (oder ausgeblendet) ist, löscht der Server seine Kennung und den IP-Hash und kürzt die Zeit auf den Tag. Vorher braucht er sie: zum Löschen des eigenen unbestätigten, für *Selbst bestätigen* nach 20 Stunden und für die IP-Regel. Folge: Der Server kann bestätigte Mülleimer keiner Kennung mehr zuordnen – auch nicht für eine Admin-Seite.
- **Meldungen ohne Kennung:** Gespeichert wird statt der Kennung ein SHA-256 aus Geheimnis (`IP_SALT`), Ziel und Kennung. Das reicht, um jede Kennung je Ziel nur einmal zu zählen; Meldungen derselben Kennung an verschiedenen Zielen lassen sich nicht verbinden. Dazu der Tag und `counts_from` (ab wann die Meldung zählt, siehe *Neue Kennungen*). Alte Meldungen mit Kennung rechnet das tägliche Aufräumen um.
- **Nur Tage und grobe Orte:** `uids` (erster/letzter Beitrag), Meldungen und bestätigte Mülleimer tragen nur den Tag; die Tages-Anker der 50-km-Regel liegen auf einem 0,1°-Raster.
- **Privatzone (Uhr):** Im Umkreis von **200 m um den Startpunkt** des Spaziergangs teilt die Uhr nichts: kein Anlegen, keine Bestätigung, keine Meldung. Dort angelegte Mülleimer bleiben dauerhaft nur auf der Uhr (Toast „Gespeichert, nicht geteilt (Privatzone)“). Ohne Startpunkt (noch kein brauchbares GPS seit START) wird ebenfalls nicht geteilt. Abschaltbar in der Connect-App (*Privatzone*, Standard an). Bereits geteilte Mülleimer in der Zone bleiben geteilt; wer das nicht will, entfernt sie auf der Uhr.
- **Kachel-Bau:** verwendet dieselbe öffentliche Sicht wie die Ebene, damit die Kacheln nichts früher verraten.
- **Bleibt offen:** In einer Gegend mit nur einem Nutzer gehören alle geteilten Mülleimer erkennbar dieser Person; die Privatzone nimmt nur die Umgebung des Starts heraus. Was vor dem 29.11.2026 sichtbar war, kann schon jemand abgerufen haben.

### API (Worker, `server/src/index.js`)

Basis `https://poo-tracker.kjoerg.workers.dev/api/v1`. Alle Antworten JSON, Koordinaten in Grad (WGS84).

**`POST /api/v1/c`** – Beiträge senden (höchstens 10 Ereignisse pro Anfrage):

```json
{"u": "<Kennung, 32 Hex-Zeichen>", "e": [
  {"t": "a", "k": "g", "la": 48.20821, "lo": 16.37381, "i": 0},
  {"t": "r", "k": "d", "la": 48.20810, "lo": 16.37300, "s": 0},
  {"t": "f", "s": 1234},
  {"t": "x", "s": 1235}
]}
```

- `t`: `a` anlegen, `r` Meldung, `f` bestätigt durch Entsorgen, `x` eigenen unbestätigten löschen.
- `k`: `g` Mülleimer, `d` Hundekot-Behälter. `i`: 1 = ungenaues GPS. `s`: Server-Kennung des geteilten Mülleimers (bei `r` auf einen OSM-Mülleimer: 0).
- Antwort `{"r": [ … ]}`, ein Ergebnis je Ereignis in derselben Reihenfolge:
  - `a`: `{"s": <id>, "f": 0|1}` (`f` = bestätigt; bei Bestätigung eines vorhandenen dessen `id`)
  - `f`: `{"ok": 1, "f": 0|1}` (Zustand danach)
  - sonst `{"ok": 1}`
  - Fehler je Ereignis: `{"err": "limit"}` (später erneut), `{"err": "far"}` (50-km-Regel, später erneut), `{"err": "bad"}` (verwerfen)
- Ganze Anfrage ungültig (kein JSON, Kennung falsch, > 10 Ereignisse): HTTP 400. Zu viele Anfragen: HTTP 429 `{"err": "rate"}`.

**`GET /api/v1/s/<ri>_<rj>`** – geteilte Ebene einer 0,4°-Wurzel (gleiches Raster wie t1):

```json
{"b": "id,k,f,dlat,dlon;…", "h": "k,dlat,dlon;…"}
```

- `b`: alle veröffentlichten geteilten Mülleimer in zufälliger Reihenfolge (`k` 1 = Mülleimer, 2 = Hundekot-Behälter; `f` 1 = bestätigt), `dlat/dlon` in 1e-5° ab der SW-Ecke der Wurzel.
- `h`: OSM-Mülleimer, die durch 2 Meldungen für alle ausgeblendet sind (veröffentlicht nach 1 bis 3 Tagen).
- Leere Wurzel: `{"b": "", "h": ""}` (immer 200). `Cache-Control: public, max-age=3600`; der Worker hält die Antwort 1 Stunde im Cloudflare-Cache.

### Datenbank (D1 `poo-tracker`, `server/migrations/`)

D1-Datenbank `poo-tracker` (Region EEUR), Tabellen über `wrangler d1 migrations apply poo-tracker --remote`; die Action wendet neue Migrationen vor jedem Deployment an.


- `bins(id, lat, lon, kind, confirmed, uid, imprecise, created, confirmed_at, ip, hidden_at, visible_at)` – `id` zufällig; `uid`/`ip`/genaue `created` nur solange unbestätigt (danach `''`/`NULL`/Tag); `visible_at` = ab wann in der Ebene, `confirmed_at` = ab wann dort *bestätigt*, `hidden_at` = ab wann dort ausgeblendet (Migrationen 0003, 0005)
- `reports(target, uid, created, ip, counts_from)` – `target` = `s:<id>` oder `o:<k>:<lat5>:<lon5>`; `uid` = Hash aus Ziel und Kennung (64 Hex-Zeichen), eindeutig je (`target`, `uid`); `created` = Tag; `counts_from` = ab wann die Meldung zählt
- `hidden_osm(kind, lat5, lon5, root, created, visible_at)` – OSM-Mülleimer mit 2 Meldungen; `visible_at` = ab wann in der Ebene
- `counters(day, key, n_add, n_other, anchor_lat, anchor_lon)` – `key` = `u:<Kennung>`, `ip:<Hash>` oder `root:<Wurzel>` (dort: neue unbestätigte / ausgeblendete des Tages); Anker auf 0,1° gerundet
- `trusted(uid, note, created)` – vertrauenswürdige Kennungen (Migration 0002)
- `uids(uid, first_seen, last_seen)` – an welchem Tag eine Kennung zuerst und zuletzt beigetragen hat (`first_seen` = der Tag nach dem ersten Beitrag) (Migration 0004; bestehende Kennungen übernehmen das Datum ihres ersten Mülleimers bzw. ihrer ersten Meldung)

**Auffälliges finden** (bis es die Admin-Seite gibt), z. B. die Wurzeln mit den meisten neuen unbestätigten Mülleimern der letzten 24 Stunden:

```bash
npx wrangler d1 execute poo-tracker --remote --command "SELECT root, COUNT(*) AS n, COUNT(DISTINCT uid) AS kennungen FROM bins WHERE confirmed = 0 AND created > unixepoch() - 86400 GROUP BY root ORDER BY n DESC LIMIT 10"
```

**Ausgeblendeten Mülleimer wiederherstellen** (z. B. nach Unfug):

```bash
npx wrangler d1 execute poo-tracker --remote --command "UPDATE bins SET hidden_at = NULL WHERE id = <id>"
```

Ausgeblendeten OSM-Mülleimer: `DELETE FROM hidden_osm WHERE kind = <k> AND lat5 = <lat5> AND lon5 = <lon5>`. Die Meldungen dazu sind beim Ausblenden schon gelöscht worden.

### Uhr

- **Kennung:** 32 Hex-Zeichen zufällig, erzeugt bei der Zustimmung; wird gelöscht, wenn das Teilen ausgeschaltet wird.
- **Privatzone** (`PrivacyZone`): siehe *Privatsphäre*. Eigene Mülleimer aus der Zone tragen statt einer Server-Kennung den Wert -1 und werden nie eingereiht.
- **Alte Nummern** (`ShareQueue.dropOldNumbers`, bei jedem App-Start): Eigene Mülleimer mit einer alten fortlaufenden Server-Kennung (unter 1 000 000) werden erneut als *ungenau* gesendet und bekommen mit der Antwort ihre neue Nummer – ungenau, damit das nie etwas bestätigt. Wartende Beiträge und lokal gemeldete Mülleimer mit alter Nummer werden verworfen.
- **Warteschlange** (`ShareQueue`): Anlegen, Meldungen, Bestätigungen, Löschen werden gespeichert und gesendet, wenn das Handy verbunden ist und gerade nichts geladen wird – bis zu 10 pro Anfrage, nach Fehlern später erneut (auch beim nächsten Spaziergang). Nach dem Update werden die bisherigen eigenen Mülleimer einmal automatisch eingereiht (nur mit Zustimmung).
- **Geteilte Ebene** (`SharedLoader`): je Wurzel im ±500-m-Quadrat, gültig 1 Stunde; ersetzt die geteilten Mülleimer anderer Nutzer dieser Wurzel. Eigene Mülleimer (mit Server-Kennung) werden nicht doppelt angezeigt, übernehmen aber den Status *bestätigt*.
- **Anzeige:** unbestätigte Mülleimer anderer Nutzer als Ring statt gefülltem Punkt (Karte und Pfeilseite), auf der Pfeilseite zusätzlich „unbestätigt“. Eigene Mülleimer zeigt die eigene Uhr immer gefüllt; für andere bleiben sie unbestätigt, bis sie bestätigt sind. Aus der Ebene übernimmt die Uhr für eigene Mülleimer nur den Wechsel auf *bestätigt*, nie zurück (die Ebene zeigt ihn Tage später als die Antwort des Servers).
- **Aktionsmenü:** *Mülleimer anlegen* und *Hundekot-Behälter anlegen*. Steht dort schon ein unbestätigter geteilter Mülleimer derselben Art (≤ 8 m), fragt die Uhr „Ist noch da?“ → *Bestätigen* statt eines Duplikats; beim eigenen erst 20 Stunden nach dem Anlegen, vorher „Schon gespeichert – bestätigen ab morgen“.
- **Startmenü** (MENU halten am Startbildschirm): unter *Online-Mülleimer* „Geteilt: 5 · wartend: 0“.

### Kachel-Bau mit geteilten Mülleimern

Die Action exportiert vor dem Bau die öffentliche Sicht der geteilten Mülleimer (nur veröffentlichte; *bestätigt* und *ausgeblendet* erst ab ihrem Veröffentlichungszeitpunkt) (`wrangler d1 execute --remote --json`) und übergibt ihn an `build_tiles.py --shared … --delete-sql …`: OSM-Mülleimer ≤ 8 m neben einem bestätigten geteilten gleicher Art fallen aus den Kacheln; unbestätigte geteilte ≤ 8 m neben einem OSM-Mülleimer werden nach dem Deployment gelöscht. Klappt der Export nicht (z. B. Token ohne D1-Recht), werden die Kacheln nur aus OSM gebaut (Warnung im Lauf).

### Test

- `server/test/api_test.sh` gegen `wrangler dev --local --var TEST_IP_HEADER:X-Test-IP --var UID_MIN_AGE_S:0 --var MAX_ROOT_ADDS:100000 --var MAX_ROOT_HIDES:100000 --var PUBLISH_MIN_S:0 --var PUBLISH_SPAN_S:0` (92 Prüfungen, darunter Angriffe: zweite Kennung von derselben IP oder aus demselben IPv6-/64 meldet weg / bestätigt, 50 km bei Meldung und Bestätigung und für eine neue Kennung von derselben IP, 25 Anfragen pro Minute).
- `server/test/hardening_test.sh [Adresse] [persist-Ordner]` gegen `wrangler dev --local --var TEST_IP_HEADER:X-Test-IP --test-scheduled` (echte Regeln; 28 Prüfungen: zufällige Nummer, verzögerte Veröffentlichung, neue Kennung zählt nicht, Vergessen beim Bestätigen, Meldungen ohne Kennung, 60 neue / 10 ausgeblendete je Wurzel, ausgeblendete OSM-Mülleimer laufen ab, nur Tage und grobe Anker). Liest und ändert dafür die lokale D1.
- `server/test/self_confirm_test.sh` gegen einen Dev-Server mit `--var TEST_IP_HEADER:X-Test-IP --var SELF_CONFIRM_S:0`.

Nie gegen den echten Server ausführen; `TEST_IP_HEADER`, `UID_MIN_AGE_S`, `MAX_ROOT_ADDS`, `MAX_ROOT_HIDES`, `PUBLISH_MIN_S`, `PUBLISH_SPAN_S` und `SELF_CONFIRM_S` nie in Produktion setzen.

## Offen

- Benachrichtigung bei `ALARM`-Logzeilen und Admin-Seite (Etappe C).
- Erledigt: Die automatischen Aufruf-Logs des Workers sind abgeschaltet (`observability.logs.invocation_logs: false`); gespeichert werden nur die eigenen Logzeilen ohne Position und Kennung (3 Tage im Gratis-Konto).
- Cloudflare-Token: eigenes Cloudflare-Konto nur für dieses Projekt oder zumindest ein Token nur mit Workers Scripts und D1 (Konto-Sache, nicht im Repository lösbar).
- Nach dem Ausrollen einmal im Dashboard nachsehen, dass unter Logs keine Einträge `GET https://…` mehr entstehen.
- Erledigt: `IP_SALT` ist als Secret gesetzt (geprüft 29.11.2026 mit `wrangler secret list`); ausgeblendete OSM-Mülleimer laufen nach 180 Tagen ab.
