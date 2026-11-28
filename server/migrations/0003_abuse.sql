-- Abuse protection (docs/spec-server.md, "Missbrauch").
-- ip: daily salted IP hash of the adder / reporter, cleared after 1 day by the
-- daily cleanup. Used for "2 reports need 2 IPs" and "a confirmation never
-- counts from the IP that added the bin".
-- hidden_at: bin hidden by 2 reports; restorable by hand, deleted after 90 days.
ALTER TABLE bins ADD COLUMN ip TEXT;
ALTER TABLE bins ADD COLUMN hidden_at INTEGER;
ALTER TABLE reports ADD COLUMN ip TEXT;
CREATE INDEX bins_hidden ON bins (hidden_at) WHERE hidden_at IS NOT NULL;
