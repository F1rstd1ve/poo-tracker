#!/usr/bin/env bash
# Hardening and privacy rules of the Gassi-Server (docs/spec-server.md,
# "Missbrauch" and "Privatsphäre"): a new Kennung does not count yet, the
# limits per root, delayed publication, and what the server forgets.
#
#   server/test/hardening_test.sh [base URL] [persist dir]
#
# Needs a local dev server with the real rules (no UID_MIN_AGE_S / MAX_ROOT_*
# / PUBLISH_* overrides) and access to the same local D1 to look at what is
# stored and to make things "older":
#   cd server
#   npx wrangler d1 migrations apply poo-tracker --local
#   npx wrangler dev --local --var TEST_IP_HEADER:X-Test-IP --test-scheduled
# With a persist dir (wrangler --persist-to <dir>) pass it as second argument.
# Never run it against production. Needs curl, jq, awk, openssl, npx.
set -u
export LC_ALL=C
BASE="${1:-http://localhost:8787}"
PERSIST="${2:-}"
API="$BASE/api/v1"
cd "$(dirname "$0")/.." || exit 1
WRANGLER="${WRANGLER:-npx --yes wrangler@4.160.0}"
PASS=0; FAIL=0
check() { if [ "$2" == "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1: want $2, got $3"; fi; }

sql() { # <SQL>  -> JSON rows of the last statement
  local args=(d1 execute poo-tracker --local --json --command "$1")
  [ -n "$PERSIST" ] && args+=(--persist-to "$PERSIST")
  $WRANGLER "${args[@]}" 2>/dev/null | jq -c '.[-1].results'
}
one() { sql "$1" | jq -c '.[0] | [.[]]'; } # values of the first row, e.g. [1,0]
new_uid() { openssl rand -hex 16; }
new_ip()  { echo "10.$((RANDOM % 256)).$((RANDOM % 256)).$((RANDOM % 256))"; }
post() { # <uid> <ip> <events>  -> sets BODY
  BODY=$(curl -s -X POST -H 'Content-Type: application/json' -H "X-Test-IP: $2" --data-binary "{\"u\":\"$1\",\"e\":$3}" "$API/c")
}
res() { echo "$BODY" | jq -c ".r[$1]"; }
# Make Kennungen 4 days older (they count 3 days after the day they came).
age() {
  local list="" u
  for u in "$@"; do list+="${list:+,}'$u'"; done
  sql "UPDATE uids SET first_seen = first_seen - 345600 WHERE uid IN ($list)" > /dev/null
}
layer() { curl -s "$API/s/$1"; }
in_layer() { layer "$ROOT" | jq -r '.b' | tr ';' '\n' | grep "^$1," || true; }

# Random remote root (Southern Ocean) for this run; positions in 1e-5 degrees
# from its SW corner.
RI=$((60 + RANDOM % 40)); RJ=$((100 + RANDOM % 300)); ROOT="${RI}_${RJ}"
pt() { awk -v r="$1" -v d="$2" -v o="$3" 'BEGIN { printf "%.5f", r * 0.4 - o + d / 1e5 }'; }
la() { pt "$RI" "$1" 90; }
lo() { pt "$RJ" "$1" 180; }
ev_add() { printf '{"t":"a","k":"g","la":%s,"lo":%s,"i":0}' "$(la "$1")" "$(lo "$2")"; }
ev_osm() { printf '{"t":"r","k":"g","la":%s,"lo":%s,"s":0}' "$(la "$1")" "$(lo "$2")"; }
echo "Gassi-Server hardening test against $BASE (root $ROOT)"

echo "a new bin: random number, public only after 1 to 3 days"
U1=$(new_uid); U2=$(new_uid); IP1=$(new_ip); IP2=$(new_ip)
post "$U1" "$IP1" "[$(ev_add 1000 1000)]"; S=$(echo "$BODY" | jq -r '.r[0].s')
check "number is random, above the old consecutive ones" 1 "$([ "$S" -ge 1000000 ] && [ "$S" -le 16777215 ] && echo 1)"
check "not in the public layer yet" "" "$(in_layer "$S")"
check "stored: Kennung kept while unconfirmed, public in 1 to 3 days" "[1,1]" \
  "$(one "SELECT uid = '$U1', visible_at - created BETWEEN 86400 AND 259200 FROM bins WHERE id = $S")"

echo "a new Kennung does not count yet"
post "$U2" "$IP2" "[$(ev_add 1000 1000)]"
check "new uid adds the same bin from another IP -> not confirmed" "{\"s\":$S,\"f\":0}" "$(res 0)"
post "$U2" "$IP2" "[{\"t\":\"f\",\"s\":$S}]"
check "new uid disposes there -> not confirmed" '{"ok":1,"f":0}' "$(res 0)"
age "$U2"
post "$U2" "$IP2" "[{\"t\":\"f\",\"s\":$S}]"
check "uid known long enough disposes there -> confirmed" '{"ok":1,"f":1}' "$(res 0)"

echo "a confirmed bin: Kennung, IP hash and exact time are forgotten"
check "stored: no Kennung, no IP hash, day only, shown as confirmed later" "[1,1,0,1]" \
  "$(one "SELECT uid = '', ip IS NULL, created % 86400, confirmed_at > unixepoch() + 86000 FROM bins WHERE id = $S")"
post "$U1" "$IP1" "[{\"t\":\"x\",\"s\":$S}]"
check "the former owner cannot delete it any more" '{"err":"bad"}' "$(res 0)"
sql "UPDATE bins SET visible_at = 1 WHERE id = $S" > /dev/null
post "$U1" "$IP1" "[$(ev_add 1500 1500)]" # purges the cached layer of the root
check "published: in the layer, still shown as unconfirmed" "$S,1,0" "$(in_layer "$S" | cut -d, -f1-3)"
sql "UPDATE bins SET confirmed_at = 1 WHERE id = $S" > /dev/null
post "$U1" "$IP1" "[$(ev_add 1600 1600)]"
check "later: shown as confirmed" "$S,1,1" "$(in_layer "$S" | cut -d, -f1-3)"

echo "reports: stored without the Kennung, gone once the bin is hidden"
U3=$(new_uid); U4=$(new_uid); U5=$(new_uid); IP4=$(new_ip); IP5=$(new_ip)
post "$U3" "$(new_ip)" "[$(ev_add 2000 2000)]"; B=$(echo "$BODY" | jq -r '.r[0].s')
R="[{\"t\":\"r\",\"s\":$B}]"
post "$U4" "$IP4" "$R"; post "$U5" "$IP5" "$R"
check "2 new uids from 2 IPs report -> bin stays" "[1]" "$(one "SELECT hidden_at IS NULL FROM bins WHERE id = $B")"
check "stored: 2 reports, hash instead of Kennung, day only" "[2,64,0]" \
  "$(one "SELECT COUNT(*), MIN(length(uid)), MAX(created % 86400) FROM reports WHERE target = 's:$B'")"
age "$U4"
post "$U4" "$IP4" "$R"
check "only one of them known long enough -> bin stays" "[1]" "$(one "SELECT hidden_at IS NULL FROM bins WHERE id = $B")"
age "$U5"
post "$U5" "$IP5" "$R"
check "both known long enough -> hidden (in the layer after 1 to 3 days), Kennung gone" "[1,1]" \
  "$(one "SELECT hidden_at > unixepoch() + 86000, uid = '' FROM bins WHERE id = $B")"
check "its reports are deleted" "[0]" "$(one "SELECT COUNT(*) FROM reports WHERE target = 's:$B'")"
post "$(new_uid)" "$(new_ip)" "[$(ev_add 2000 2000)]"
check "for the server the bin is gone at once: adding there makes a new one" 1 "$([ "$(echo "$BODY" | jq -r '.r[0].s')" != "$B" ] && echo 1)"

echo "at most 10 bins hidden per root and day"
# (one is hidden already by the test above)
UA=$(new_uid); UB=$(new_uid); IPA=$(new_ip); IPB=$(new_ip)
O10="["; for i in $(seq 1 10); do O10+="$(ev_osm $((3000 + i * 10)) 3000),"; done; O10="${O10%,}]"
O2="[$(ev_osm 3200 3000)]"
post "$UA" "$IPA" "$O10"; post "$UA" "$IPA" "$O2"
post "$UB" "$IPB" "$O10"; post "$UB" "$IPB" "$O2"
check "new uids: no OSM bin hidden" "[0]" "$(one "SELECT COUNT(*) FROM hidden_osm WHERE root = '$ROOT'")"
age "$UA" "$UB"
# (a stored report keeps its "counts from" day; sending it again updates it)
post "$UB" "$IPB" "$O10"; post "$UB" "$IPB" "$O2"
check "only one of them known long enough: no OSM bin hidden" "[0]" "$(one "SELECT COUNT(*) FROM hidden_osm WHERE root = '$ROOT'")"
post "$UA" "$IPA" "$O10"; post "$UA" "$IPA" "$O2"
check "11 OSM bins reported by 2 known uids -> only 9 more hidden, public later" "[9,9]" \
  "$(one "SELECT COUNT(*), SUM(visible_at > unixepoch() + 86000) FROM hidden_osm WHERE root = '$ROOT'")"
check "not in the public layer yet" "" "$(layer "$ROOT" | jq -r '.h')"

echo "daily cleanup: hidden OSM bins come back after 180 days, old reports get hashed"
OLD=$(new_uid)
sql "UPDATE hidden_osm SET created = created - 181 * 86400 WHERE root = '$ROOT' AND lat5 IN (SELECT MIN(lat5) FROM hidden_osm WHERE root = '$ROOT'); INSERT INTO reports (target, uid, created, ip) VALUES ('o:1:1:$RJ', '$OLD', unixepoch(), NULL)" > /dev/null
curl -s "$BASE/__scheduled?cron=41+2+*+*+*" > /dev/null
sleep 1
check "cleanup removed the expired hidden OSM bin" "[8]" "$(one "SELECT COUNT(*) FROM hidden_osm WHERE root = '$ROOT'")"
check "a report stored with the Kennung is hashed, day only" "[1,64,0,1]" \
  "$(one "SELECT COUNT(*), MIN(length(uid)), MAX(created % 86400), MIN(counts_from IS NOT NULL) FROM reports WHERE target = 'o:1:1:$RJ'")"

echo "only coarse values are stored"
check "first position of the day on a 0.1 degree grid" "[0]" \
  "$(one "SELECT COUNT(*) FROM counters WHERE anchor_lat IS NOT NULL AND (abs(anchor_lat * 10 - round(anchor_lat * 10)) > 0.000001 OR abs(anchor_lon * 10 - round(anchor_lon * 10)) > 0.000001)")"
check "Kennungen: first and last day only" "[0]" "$(one "SELECT COUNT(*) FROM uids WHERE first_seen % 86400 != 0 OR last_seen % 86400 != 0")"

echo "at most 60 new unconfirmed bins per root and day"
RJ=$((RJ == 399 ? 100 : RJ + 1)); ROOT="${RI}_${RJ}"
batch10() { local i out="["; for i in $(seq 0 9); do out+="$(ev_add $((5000 + ($1 + i) * 30)) 5000),"; done; echo "${out%,}]"; }
for g in 0 1; do
  U=$(new_uid); IP=$(new_ip)
  for k in 0 1 2; do post "$U" "$IP" "$(batch10 $((g * 30 + k * 10)))"; done
  check "uid $((g + 1)): adds accepted" 10 "$(echo "$BODY" | jq '[.r[] | select(.f == 0)] | length')"
done
UX=$(new_uid); IPX=$(new_ip)
post "$UX" "$IPX" "[$(ev_add 9000 9000)]"
check "61st new bin in the root (another uid and IP) -> limit" '{"err":"limit"}' "$(res 0)"
RJ=$((RJ == 399 ? 100 : RJ + 1))
post "$UX" "$IPX" "[$(ev_add 100 100)]"
check "same uid in the next root -> accepted" 0 "$(echo "$BODY" | jq -r '.r[0].f')"

echo "passed $PASS, failed $FAIL"; [ "$FAIL" -eq 0 ]
