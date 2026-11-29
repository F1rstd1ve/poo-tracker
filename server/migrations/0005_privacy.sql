-- Privacy of the public layer (docs/spec-server.md, "Privatsphäre").

-- Delayed publication: a bin is in the layer from visible_at on, a hidden OSM
-- bin in its hidden list from visible_at on. bins.confirmed_at now means
-- "shown as confirmed from", bins.hidden_at "hidden in the layer from".
-- Everything that exists today stays public (0).
ALTER TABLE bins ADD COLUMN visible_at INTEGER NOT NULL DEFAULT 0;
ALTER TABLE hidden_osm ADD COLUMN visible_at INTEGER NOT NULL DEFAULT 0;

-- Reports: uid becomes a keyed hash of target and Kennung (the daily cleanup
-- converts the old rows), counts_from says from when the report counts.
ALTER TABLE reports ADD COLUMN counts_from INTEGER;

-- Random numbers for the existing bins. Consecutive numbers showed which
-- bins were added together. The new range (1000000 to 16777215) starts above
-- every old number (the highest was 17), so an old number can never hit
-- another bin, and stays exact as a 32 bit float on the watch.
CREATE TABLE renum (old INTEGER PRIMARY KEY, new INTEGER NOT NULL UNIQUE);
INSERT INTO renum (old, new)
SELECT id, 1000000 + (random() & 2147483647) % 15777216 FROM bins;
UPDATE reports
SET target = 's:' || (SELECT new FROM renum WHERE old = CAST(substr(target, 3) AS INTEGER))
WHERE target LIKE 's:%' AND CAST(substr(target, 3) AS INTEGER) IN (SELECT old FROM renum);
UPDATE bins SET id = (SELECT new FROM renum WHERE old = bins.id);
DROP TABLE renum;

-- Reports whose bin no longer exists or is hidden already are not needed.
DELETE FROM reports
WHERE target LIKE 's:%'
  AND CAST(substr(target, 3) AS INTEGER) NOT IN (SELECT id FROM bins WHERE hidden_at IS NULL);
DELETE FROM reports
WHERE target IN (SELECT 'o:' || kind || ':' || lat5 || ':' || lon5 FROM hidden_osm);

-- Data minimisation: a confirmed or hidden bin no longer needs the Kennung,
-- the IP hash or the exact time. Only days are kept for reports and Kennungen.
UPDATE bins
SET uid = '', ip = NULL, created = created / 86400 * 86400,
    confirmed_at = CASE WHEN confirmed = 1 THEN COALESCE(confirmed_at, created) / 86400 * 86400 ELSE confirmed_at END
WHERE confirmed = 1 OR hidden_at IS NOT NULL;
UPDATE reports SET created = created / 86400 * 86400;
UPDATE uids SET first_seen = first_seen / 86400 * 86400, last_seen = last_seen / 86400 * 86400;
UPDATE hidden_osm SET created = created / 86400 * 86400;

CREATE INDEX bins_visible ON bins (root, visible_at);
