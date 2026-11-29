-- Hardening of the abuse protection (docs/spec-server.md, "Missbrauch").
-- uids: when a Kennung was first and last seen. Reports and confirmations of
-- other people's bins only count once the Kennung is a few days old; rows are
-- deleted 12 months after the last use.
CREATE TABLE uids (
  uid        TEXT    PRIMARY KEY,
  first_seen INTEGER NOT NULL,
  last_seen  INTEGER NOT NULL
) WITHOUT ROWID;
CREATE INDEX uids_last_seen ON uids (last_seen);

-- Kennungen that already contributed keep their age.
INSERT OR IGNORE INTO uids (uid, first_seen, last_seen)
SELECT uid, MIN(created), MAX(created)
FROM (SELECT uid, created FROM bins UNION ALL SELECT uid, created FROM reports)
GROUP BY uid;

-- Daily cleanup of expired hidden OSM bins.
CREATE INDEX hidden_osm_created ON hidden_osm (created);
