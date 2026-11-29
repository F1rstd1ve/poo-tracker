# Eigener Gassi-Server: schnelle Mülleimer-Kacheln und geteilte Mülleimer

Ersetzt den Teilen-Teil von [ADR 0004](0004-muelleimer-aus-osm-teilen-ueber-osm-notizen.md) (OSM-Notizen) und das direkte Laden vom öffentlichen Overpass-Server innerhalb des Abdeckungsgebiets.

Im Feldtest kamen OSM-Mülleimer nie auf der Uhr an: Die öffentlichen Overpass-Server brauchen selbst für winzige Abfragen 30–45 s oder antworten mit 502/504. Die Uhr bricht dann mit -2 ab (BLE_HOST_TIMEOUT, „Handy hat nicht rechtzeitig geantwortet“). Garmin selbst bietet keinen gemeinsamen Speicher für Connect-IQ-Apps; Daten zwischen Nutzern lassen sich nur über einen eigenen Server teilen.

Deshalb betreibt Gassi-Depot einen eigenen **Gassi-Server** auf Cloudflare (Gratis-Konto):

- **Mülleimer-Kacheln** (Etappe A): Eine GitHub Action bereitet wöchentlich die OSM-Daten für Deutschland, Österreich und die Schweiz auf (Geofabrik-Extrakt, `osmium tags-filter`). Daraus entstehen fertige, kleine Kachel-Dateien (höchstens etwa 10 KB, in der Stadt kleiner, am Land größer), die Cloudflare kostenlos und unbegrenzt ausliefert. Außerhalb dieser drei Länder fällt die Uhr auf den öffentlichen Overpass-Server zurück.
- **Geteilte Mülleimer** (Etappe B): Ein Cloudflare Worker mit D1-Datenbank nimmt angelegte Mülleimer und Meldungen entgegen. Ein neuer Mülleimer ist sofort für alle sichtbar, aber *unbestätigt*; *bestätigt* wird er, wenn ein zweiter Nutzer ihn anlegt oder dort entsorgt. „Derselbe Mülleimer“ heißt gleiche Art und höchstens 8 m Abstand (15 m wären zu grob: echte Mülleimer stehen oft 10–15 m auseinander, und ein Hundekot-Behälter neben einem Mülleimer muss getrennt bleiben); ungenaues GPS bestätigt nie. **Selbst bestätigen** (Nachtrag 11.11.2026): Mit wenigen Nutzern bliebe fast alles unbestätigt und würde nach 6 Monaten gelöscht. Deshalb bestätigt auch derselbe Nutzer seinen Mülleimer, wenn er frühestens 20 Stunden nach dem Anlegen wieder dort ist (Entsorgt dort, oder erneut anlegen → „Ist noch da – bestätigen?“). Wer an verschiedenen Tagen physisch am selben Ort steht, hat ihn wirklich gesehen; das zu fälschen ist viel Aufwand für wenig Wirkung, und Unsinn räumt die Admin-Seite weg. 20 Stunden statt „anderer Kalendertag“, damit 23:50 und 0:10 nicht zählen. Auf der eigenen Uhr erscheinen eigene Mülleimer immer gefüllt (wer ihn angelegt hat, weiß, dass er da ist); „unbestätigt“ ist ein Schutz für die anderen Nutzer. **Vertrauenswürdige Kennungen** (Tabelle `trusted`, von Hand gepflegt, z. B. die Uhr des Entwicklers): deren Mülleimer sind mit genauem GPS sofort für alle bestätigt – sonst blieben gerade die sorgfältig erfassten Mülleimer dort unbestätigt, wo (noch) niemand anderes die App nutzt. Unbestätigte verschwinden nach 6 Monaten, jeder Mülleimer verschwindet nach 2 Meldungen verschiedener Nutzer. Höchstens 30 neue Mülleimer und 30 Meldungen pro Kennung und Tag.
- **Teilen** braucht eine ausdrückliche Zustimmung beim ersten Start (Garmin-Vorgabe: Standortdaten nur mit Opt-in). Die Uhr verwendet eine zufällige, anonyme Kennung; Beiträge stehen unter CC0. Übertragen werden nur Mülleimer-Positionen, Art, Kennung, Zeit und grobe Kachel-Nummern.
- **OSM gegen geteilt:** Steht ein OSM-Mülleimer gleicher Art innerhalb von 8 m, verschwindet ein *unbestätigter* geteilter Mülleimer; ein *bestätigter* geteilter Mülleimer bleibt, und der OSM-Mülleimer wird ausgeblendet – zwei Nutzer haben ihn tatsächlich gesehen.
- Geteilte Mülleimer kommen als eigene, dynamische Ebene je 0,4°-Wurzel vom Worker (1 Stunde Zwischenspeicher), weltweit; die OSM-Kacheln bleiben statisch. Die Uhr sammelt Beiträge in einer Warteschlange und sendet sie gebündelt, sobald das Handy verbunden ist; bisherige eigene Mülleimer werden nach dem Update einmal hochgeladen. Kein App-Schlüssel (öffentliches Repository); Schutz über Tagesgrenzen je Kennung und IP-Adresse und eine 50-km-Regel.
- In OpenStreetMap wird nichts automatisch eingetragen (das wäre ein „Import“ mit Abstimmungspflicht).
- Der Code liegt in einem öffentlichen GitHub-Repository (`server/`, `pipeline/`); Schlüssel und Zugangsdaten nie.

## Considered Options

- **Weiter öffentliches Overpass**: kein Betrieb, aber in der Praxis zu langsam für den Weg über das Handy. Verworfen.
- **Mülleimer-Paket fest in der App**: zuverlässig, aber nur für ein Gebiet und ohne Teilen. Verworfen als bloßer Workaround.
- **OSM-Notizen** (ADR 0004): Andere sehen einen Mülleimer erst, wenn ihn Freiwillige eintragen; viele automatische Notizen sind in der OSM-Gemeinschaft unerwünscht. Verworfen als Hauptweg.
- **Eigener Mietserver** (ca. 5 €/Monat) oder Firebase/Supabase: mehr Wartung bzw. Kosten. Cloudflare liefert statische Dateien gratis und unbegrenzt.

## Consequences

- Datenschutzerklärung (Deutsch/Englisch) und Zustimmungsabfrage sind Pflicht, ebenso „© OpenStreetMap-Mitwirkende“ in App und Store.
- Die Server-Adresse ist in der App fest eingebaut; ein Adresswechsel braucht ein App-Update.
- Wer Konten verwaltet: Cloudflare-Konto, `wrangler login` und das GitHub-Secret richtet der Nutzer ein.

## Nachtrag 28.11.2026: Missbrauchsschutz ohne Login

Ein Sicherheits-Check zeigte: Weil sich jeder beliebig viele Kennungen ausdenken kann, hätte eine einzelne Person mit 2 Kennungen jeden Mülleimer wegmelden oder eigene Fake-Mülleimer bestätigen können, und ein Skript hätte das Gratis-Kontingent leerfluten können. Ein Login oder App-Schlüssel hilft nicht (der Schlüssel stünde lesbar in der App). Stattdessen:

- **2 Meldungen brauchen 2 IP-Adressen** (oder 2 Tage), und eine **Bestätigung zählt nicht von der IP-Adresse des Anlegens** am selben Tag. Eine Fälschung braucht damit zwei Internetanschlüsse. IP-Adressen nur als Tages-Hash, bei Mülleimern und Meldungen nach 1 Tag gelöscht.
- **Ausblenden statt Löschen:** gemeldete Mülleimer 90 Tage wiederherstellbar.
- **50-km-Regel** auch für Meldungen und Bestätigungen.
- **Anfrage-Bremse** pro IP (Cloudflare Rate Limiting, 20 POST / 60 GET pro Minute).

Verworfen: Position beim Bestätigen mitschicken und prüfen – die Positionen aller Mülleimer sind öffentlich, ein Skript schickt sie einfach mit; der Schutz wäre gering, bräuchte aber ein App-Update und mehr Standortdaten.

## Nachtrag 29.11.2026: Härtung nach einer zweiten Prüfung

Die Regeln vom 28.11. hingen fast ganz an der IP-Adresse, und Kennungen kosteten nichts. Ergänzt:

- **IPv6 als /64-Netz:** Ein Anschluss hat ein ganzes /64; mit der vollen Adresse wären „2 IP-Adressen“, Tagesgrenzen und Anfrage-Bremse dort wirkungslos gewesen.
- **Neue Kennungen zählen erst nach 3 Tagen** bei Meldungen und beim Bestätigen fremder Mülleimer. Anlegen und Selbst bestätigen bleiben sofort möglich. In Kauf genommen: Wer das Teilen aus- und einschaltet, wartet erneut.
- **50-km-Regel auch je IP-Adresse**, damit eine neue Kennung vom selben Anschluss kein neues Gebiet bekommt.
- **Grenzen je Wurzel in 24 Stunden** (60 neue unbestätigte, 10 ausgeblendete Mülleimer) als Deckel für alles, was mehrere Kennungen und Anschlüsse zusammen an einem Ort tun; dazu `ALARM`-Logzeilen.
- **Ausgeblendete OSM-Mülleimer laufen nach 180 Tagen ab** statt für immer zu verschwinden.
- **Anfrage-Bremse lehnt ab, wenn sie fehlt oder ausfällt.**

Bewusst **nicht** geändert: Die IP-Bindung gilt weiter nur am selben Tag, der IP-Prüfwert wird nach 1 Tag gelöscht. Eine längere Bindung hätte zwei echte Nutzer hinter demselben Anschluss länger ausgebremst und mehr Daten länger gespeichert.

## Nachtrag 29.11.2026 (2): Privatsphäre der öffentlichen Ebene

Die Ebene enthielt nie Kennung oder Zeit. Trotzdem ließ sich ablesen, wer wo unterwegs ist: fortlaufende Nummern verbanden die Mülleimer einer Person (ein Spaziergang, das einmalige Hochladen = Wohngegend), neue Mülleimer waren sofort sichtbar, sofort bestätigte waren als die der vertrauenswürdigen Uhr erkennbar, und der Wechsel auf *bestätigt* zeigte, wann jemand wiederkam. Mit Zugang zur Datenbank kam ein Orts- und Zeitverlauf je Kennung dazu. Zu diesem Zeitpunkt nutzte nur die Uhr des Entwicklers die App – der günstigste Moment für einen Umbau ohne Übergangslogik:

- **Zufällige Nummern**, die bestehenden einmalig ersetzt. Die Uhr schickt eigene Mülleimer mit alter Nummer erneut (als ungenau, damit nichts bestätigt wird) und bekommt die neue Nummer mit der Antwort – derselbe Weg wie das Hochladen nach dem Update, ohne Abgleich über die Position.
- **Verzögert veröffentlichen**, je Mülleimer zufällig 1 bis 3 Tage, ebenso *bestätigt* und *ausgeblendet*. Ein fester Tagesstapel hätte die Mülleimer eines Tages weiter als zusammengehörig gezeigt. In Kauf genommen: Andere sehen einen neuen Mülleimer bis zu 3 Tage später.
- **Vergessen beim Bestätigen**: Kennung, IP-Hash und genaue Zeit braucht der Server nur, solange ein Mülleimer unbestätigt ist. In Kauf genommen: Eine spätere Admin-Seite kann bestätigte Mülleimer keiner Kennung zuordnen; gegen Unfug bleiben die Grenzen je Wurzel und das Ausblenden.
- **Meldungen ohne Kennung** (Hash je Ziel mit Geheimnis), einzelne nur 180 Tage, nach dem Ausblenden gelöscht.
- **Privatzone**: 200 m um den Startpunkt teilt die Uhr nichts. Gegen die Wohngegend hilft keine Server-Regel, solange in einer Gegend nur eine Person beiträgt.
- **Lieferkette**: Die fremde Deploy-Action ist ersetzt; Wrangler kommt über ein Lockfile, GitHub-Actions sind auf einen Commit festgenagelt. Wer den Token bekommt, könnte sonst Server-Code einspielen, der echte IP-Adressen mitschreibt.

Verworfen: Kennung auf der Uhr regelmäßig wechseln (bräche *Selbst bestätigen*, das Löschen eigener Mülleimer und die 3-Tage-Regel).
