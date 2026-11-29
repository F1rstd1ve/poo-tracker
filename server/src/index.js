// Gassi-Server (ADR 0006), Etappe B: shared Mülleimer.
//
// Contract: docs/spec-server.md, section "Etappe B – Geteilte Mülleimer".
// Static files (tiles under /t1, pages) are served by the assets binding;
// this script runs only for /api/* (run_worker_first in wrangler.jsonc).
//
//   POST /api/v1/c            batch of up to 10 events (a / r / f / x)
//   GET  /api/v1/s/<ri>_<rj>  shared layer of one 0.4 degree root
//   scheduled()               daily cleanup
//
// Abuse protection (docs/spec-server.md, "Missbrauch"): request rate per IP
// (Cloudflare rate limiting bindings RL_POST / RL_GET), daily limits per
// Kennung and IP, the 50 km rule per Kennung and IP for every event with a
// position, daily limits per root, and the rules "2 reports need 2 IPs", "a
// confirmation never counts from the IP that added the bin" and "a new
// Kennung does not count yet". "IP" always means the network of the client
// (an IPv4 address or an IPv6 /64). IPs are only kept as a daily salted hash,
// at most 2 days.
//
// Privacy (docs/spec-server.md, "Privatsphäre"): the public layer must not
// show who was where when. Bins get random numbers, new bins, confirmations
// and hidden bins become public after a random delay of 1 to 3 days, and the
// server forgets Kennung, IP hash and exact time of a bin once it is
// confirmed. Reports are stored under a keyed hash instead of the Kennung.
//
// Plain ES module, no build step, no dependencies.

const ROOT_DEG = 0.4;
const ROOT_UNITS = 40000; // ROOT_DEG in 1e-5 degrees
const SAME_BIN_M = 8;
const FAR_M = 50000;
// The first position of the day is only kept on a 0.1 degree grid (off by up
// to about 8 km), so the 50 km rule gets this much slack.
const ANCHOR_SLACK_M = 8000;
const MAX_EVENTS = 10;
const MAX_BODY = 16384;
const MAX_ADDS = 30;
const MAX_OTHER = 30;
const LAYER_TTL = 3600;
const DAY_S = 86400;
const UNCONFIRMED_DAYS = 180;
// The same Kennung confirms its own bin when it is back there at least this
// long after adding it (ADR 0006): returning on another day is real use.
const SELF_CONFIRM_S = 20 * 3600;
// A single report waits this long for a second one.
const REPORT_DAYS = 180;
// Bins hidden by reports can be restored by hand for this long, then deleted.
const HIDDEN_DAYS = 90;
// OSM bins hidden by reports come back after this (with their reports).
const HIDDEN_OSM_DAYS = 180;
// IP hashes stored with bins and reports are cleared after this.
const IP_KEEP_S = DAY_S;
// Reports and confirmations of other people's bins only count once the
// Kennung has been known for this long (Kennungen are free to make up).
const UID_MIN_AGE_S = 3 * DAY_S;
// A Kennung is forgotten this long after its last contribution.
const UID_KEEP_DAYS = 365;
// Per root (0.4 degrees) and day (UTC): new unconfirmed bins of all Kennungen
// together, and bins hidden by reports. Beyond that "limit" / not hidden yet.
const MAX_ROOT_ADDS = 60;
const MAX_ROOT_HIDES = 10;
// New bins, confirmations and hidden bins show up in the public layer after
// a random delay between PUBLISH_MIN_S and PUBLISH_MIN_S + PUBLISH_SPAN_S.
const PUBLISH_MIN_S = DAY_S;
const PUBLISH_SPAN_S = 2 * DAY_S;
// Random bin numbers: above every old consecutive number (the highest was
// 17) and below 2^24, so a number survives unchanged even where the phone
// hands JSON numbers to the watch as 32 bit floats.
const ID_MIN = 1000000;
const ID_MAX = 16777215;
const EARTH_M = 6371008.8;
// Public default; set the secret IP_SALT to make the IP hashes unguessable.
const IP_SALT = "gassi-depot-ip-v1";

const KINDS = { g: 1, d: 2 };
const UID_RE = /^[0-9a-fA-F]{32}$/;
const LAYER_RE = /^\/api\/v1\/s\/(\d{1,3})_(\d{1,3})$/;

const OK = { ok: 1 };
const BAD = { err: "bad" };
const LIMIT = { err: "limit" };
const FAR = { err: "far" };

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    const path = url.pathname;
    const now = Math.floor(Date.now() / 1000);
    if (path === "/api/v1/c") {
      if (request.method !== "POST") return methodNotAllowed("POST");
      const ipHash = await ipHashOn(env, ipKeyOf(clientIp(request, env)), now);
      if (await tooFast(env.RL_POST, ipHash)) return tooManyRequests();
      return contribute(request, env, url, now, ipHash);
    }
    const m = LAYER_RE.exec(path);
    if (m) {
      if (request.method !== "GET") return methodNotAllowed("GET");
      const ipHash = await ipHashOn(env, ipKeyOf(clientIp(request, env)), now);
      if (await tooFast(env.RL_GET, ipHash)) return tooManyRequests();
      return layer(env, ctx, url, now, Number(m[1]), Number(m[2]));
    }
    return env.ASSETS.fetch(request);
  },

  async scheduled(controller, env, ctx) {
    ctx.waitUntil(cleanup(env));
  },
};

// ---------------------------------------------------------------- helpers

function json(obj, status = 200, headers = {}) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", ...headers },
  });
}

function badRequest(msg) {
  console.log("contribute 400: " + msg);
  return json({ err: msg }, 400, { "Cache-Control": "no-store" });
}

function methodNotAllowed(allow) {
  return json({ err: "method" }, 405, { Allow: allow });
}

function tooManyRequests() {
  return json({ err: "rate" }, 429, { "Retry-After": "60", "Cache-Control": "no-store" });
}

// Cloudflare rate limiting binding (wrangler.jsonc "ratelimits"), keyed by
// the IP hash. Without the binding, or if it fails, the request is refused
// (429, the watch retries later): an unprotected API must not go unnoticed.
async function tooFast(limiter, key) {
  if (!limiter) {
    console.warn("ALARM rate limit binding missing, request refused");
    return true;
  }
  try {
    const { success } = await limiter.limit({ key });
    return !success;
  } catch (e) {
    console.warn("ALARM rate limit failed, request refused: " + e);
    return true;
  }
}

function utcDay(now) {
  return new Date(now * 1000).toISOString().slice(0, 10);
}

// Start of the UTC day of ts: what is kept where the exact time is not needed.
function dayStart(ts) {
  return ts - (ts % DAY_S);
}

// Random integer in [0, n), n at most 2^32.
function randomInt(n) {
  const a = new Uint32Array(1);
  crypto.getRandomValues(a);
  return a[0] % n;
}

// Numeric setting that local tests may override (wrangler dev --var); never
// set these in production.
function envNum(env, name, def) {
  const v = env[name];
  if (v === undefined || v === "") return def;
  const n = Number(v);
  return Number.isFinite(n) && n >= 0 ? n : def;
}

// The network a client comes from: an IPv4 address as it is, an IPv6 address
// cut to its /64 prefix - one internet connection has a whole /64, so every
// address in it must count as the same "IP".
function ipKeyOf(ip) {
  const s = ip.split("%")[0].toLowerCase();
  if (!s.includes(":")) return s;
  const mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/.exec(s);
  if (mapped) return mapped[1];
  const [head, tail] = s.split("::");
  const h = head ? head.split(":") : [];
  const t = tail ? tail.split(":") : [];
  const groups = tail === undefined ? h : [...h, ...Array(Math.max(0, 8 - h.length - t.length)).fill("0"), ...t];
  return groups.slice(0, 4).map((g) => (parseInt(g, 16) || 0).toString(16)).join(":") + "::/64";
}

// Daily salted SHA-256 of the client network, never the address itself.
async function ipHashOn(env, ipKey, now) {
  return sha256Hex(utcDay(now) + "|" + (env.IP_SALT || IP_SALT) + "|" + ipKey);
}

function rootOf(lat, lon) {
  // Same formula as pipeline/build_tiles.py.
  return [Math.floor((lat + 90) / ROOT_DEG), Math.floor((lon + 180) / ROOT_DEG)];
}

function rootKey(lat, lon) {
  const [ri, rj] = rootOf(lat, lon);
  return ri + "_" + rj;
}

function validCoord(lat, lon) {
  return (
    typeof lat === "number" && typeof lon === "number" &&
    Number.isFinite(lat) && Number.isFinite(lon) &&
    lat >= -90 && lat < 90 && lon >= -180 && lon < 180
  );
}

function validId(s) {
  return Number.isSafeInteger(s) && s > 0;
}

function distM(lat1, lon1, lat2, lon2) {
  const r = Math.PI / 180;
  const dLat = (lat2 - lat1) * r;
  const dLon = (lon2 - lon1) * r;
  const a = Math.sin(dLat / 2) ** 2 + Math.cos(lat1 * r) * Math.cos(lat2 * r) * Math.sin(dLon / 2) ** 2;
  return 2 * EARTH_M * Math.asin(Math.min(1, Math.sqrt(a)));
}

async function sha256Hex(text) {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function clientIp(request, env) {
  // TEST_IP_HEADER is only for local tests (wrangler dev --var); never set it
  // in production, it would let clients choose their own IP for the limits.
  if (env.TEST_IP_HEADER) {
    const v = request.headers.get(env.TEST_IP_HEADER);
    if (v) return v;
  }
  return request.headers.get("CF-Connecting-IP") || "0.0.0.0";
}

function layerCacheKey(origin, root) {
  return new Request(origin + "/api/v1/s/" + root, { method: "GET" });
}

// ------------------------------------------------------- POST /api/v1/c

async function contribute(request, env, url, now, ipHash) {
  const text = await request.text();
  if (text.length > MAX_BODY) return badRequest("size");
  let body;
  try {
    body = JSON.parse(text);
  } catch {
    return badRequest("json");
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) return badRequest("json");
  if (typeof body.u !== "string" || !UID_RE.test(body.u)) return badRequest("u");
  if (!Array.isArray(body.e) || body.e.length > MAX_EVENTS) return badRequest("e");

  const day = utcDay(now);
  const uid = body.u.toLowerCase();
  const ipCounterKey = "ip:" + ipHash;
  const uKey = "u:" + uid;

  const [{ results: rows }, { results: trustedRows }, { results: uidRows }] = await env.DB.batch([
    env.DB.prepare("SELECT key, n_add, n_other, anchor_lat, anchor_lon FROM counters WHERE day = ? AND key IN (?, ?)")
      .bind(day, uKey, ipCounterKey),
    env.DB.prepare("SELECT 1 AS t FROM trusted WHERE uid = ?").bind(uid),
    env.DB.prepare("SELECT first_seen FROM uids WHERE uid = ?").bind(uid),
  ]);

  // Trusted Kennung (table trusted): its bins are confirmed at once.
  const trusted = trustedRows.length > 0;
  const minAge = envNum(env, "UID_MIN_AGE_S", UID_MIN_AGE_S);
  // A Kennung counts from the day after its first contribution (only the
  // day is stored) plus UID_MIN_AGE_S.
  const firstSeen = uidRows.length ? uidRows[0].first_seen : dayStart(now) + DAY_S;
  const c = {
    env, uid, now, day, ipHash, trusted,
    // From when reports of this Kennung count (0 = at once).
    countsFrom: trusted || minAge === 0 ? 0 : firstSeen + minAge,
    u: counterOf(rows, uKey),
    ip: counterOf(rows, ipCounterKey),
    roots: new Map(), // root -> counter "root:<root>" (adds / hides today)
    touched: new Set(), // roots whose cached layer must be purged
  };
  // Known long enough for its reports and confirmations to count.
  c.mature = c.countsFrom <= now;

  const out = [];
  for (const ev of body.e) out.push(await handleEvent(c, ev));
  // Diagnostics without positions or Kennung: event types, value types, results.
  console.log("contribute " + JSON.stringify(body.e.map((ev, i) => ({
    t: ev && ev.t, k: ev && ev.k, types: ev && typeof ev === "object" ? [typeof ev.la, typeof ev.lo, typeof ev.s, typeof ev.i] : null,
    r: out[i],
  }))));

  // Persist counters (atomic increments; the anchor is set only once a day).
  const stmts = [];
  for (const k of [c.u, c.ip, ...c.roots.values()]) {
    if (!k.dAdd && !k.dOther) continue;
    stmts.push(env.DB.prepare(
      "INSERT INTO counters (day, key, n_add, n_other, anchor_lat, anchor_lon) VALUES (?, ?, ?, ?, ?, ?) " +
      "ON CONFLICT (day, key) DO UPDATE SET n_add = n_add + excluded.n_add, n_other = n_other + excluded.n_other, " +
      "anchor_lat = COALESCE(anchor_lat, excluded.anchor_lat), anchor_lon = COALESCE(anchor_lon, excluded.anchor_lon)",
    ).bind(day, k.key, k.dAdd, k.dOther, k.anchorLat, k.anchorLon));
  }
  // Remember the Kennung once it contributed (bounded by the daily limits,
  // so made-up Kennungen cannot fill the table). Only days are stored.
  if (c.u.dAdd || c.u.dOther) {
    stmts.push(env.DB.prepare(
      "INSERT INTO uids (uid, first_seen, last_seen) VALUES (?, ?, ?) ON CONFLICT (uid) DO UPDATE SET last_seen = excluded.last_seen",
    ).bind(uid, dayStart(now) + DAY_S, dayStart(now)));
  }
  if (stmts.length) await env.DB.batch(stmts);

  // Purge the cached layer of changed roots (this data centre only; elsewhere
  // the 1 h TTL applies, as on the watch).
  if (c.touched.size) {
    const cache = caches.default;
    await Promise.all([...c.touched].map((root) => cache.delete(layerCacheKey(url.origin, root)).catch(() => false)));
  }

  return json({ r: out }, 200, { "Cache-Control": "no-store" });
}

function counterOf(rows, key) {
  const row = rows.find((r) => r.key === key);
  return {
    key,
    add: row ? row.n_add : 0,
    other: row ? row.n_other : 0,
    anchorLat: row ? row.anchor_lat : null,
    anchorLon: row ? row.anchor_lon : null,
    dAdd: 0,
    dOther: 0,
  };
}

// Counter of a root for today: add = new unconfirmed bins of all Kennungen,
// other = bins hidden by reports.
async function rootCounter(c, root) {
  let k = c.roots.get(root);
  if (!k) {
    const key = "root:" + root;
    const { results } = await c.env.DB
      .prepare("SELECT key, n_add, n_other, anchor_lat, anchor_lon FROM counters WHERE day = ? AND key = ?")
      .bind(c.day, key).all();
    k = counterOf(results, key);
    c.roots.set(root, k);
  }
  return k;
}

function overLimit(c, what) {
  return what === "add"
    ? c.u.add >= MAX_ADDS || c.ip.add >= MAX_ADDS
    : c.u.other >= MAX_OTHER || c.ip.other >= MAX_OTHER;
}

// 50 km rule: every event with a position must lie near the first position
// of the day of the Kennung and of the IP (which the first such event sets) -
// a new Kennung from the same IP does not get a new area. Only a coarse
// anchor (0.1 degrees) is kept, so the limit is FAR_M plus ANCHOR_SLACK_M:
// up to 50 km always passes, from about 66 km on never.
function far(c, lat, lon) {
  for (const k of [c.u, c.ip]) {
    if (k.anchorLat != null && distM(k.anchorLat, k.anchorLon, lat, lon) > FAR_M + ANCHOR_SLACK_M) return true;
  }
  for (const k of [c.u, c.ip]) {
    if (k.anchorLat == null) {
      k.anchorLat = Math.round(lat * 10) / 10;
      k.anchorLon = Math.round(lon * 10) / 10;
    }
  }
  return false;
}

function count(c, what) {
  for (const k of [c.u, c.ip]) {
    if (what === "add") {
      k.add++;
      k.dAdd++;
    } else {
      k.other++;
      k.dOther++;
    }
  }
}

async function handleEvent(c, ev) {
  if (!ev || typeof ev !== "object" || Array.isArray(ev)) return BAD;
  switch (ev.t) {
    case "a": return add(c, ev);
    case "r": return report(c, ev);
    case "f": return confirmByDisposal(c, ev);
    case "x": return removeOwn(c, ev);
    default: return BAD;
  }
}

// When something that happens at `from` becomes public: after a random delay
// (PUBLISH_MIN_S .. PUBLISH_MIN_S + PUBLISH_SPAN_S), so the layer shows
// neither when somebody was at a bin nor which bins belong to one walk.
function publishAt(c, from) {
  const span = envNum(c.env, "PUBLISH_SPAN_S", PUBLISH_SPAN_S);
  return from + envNum(c.env, "PUBLISH_MIN_S", PUBLISH_MIN_S) + (span ? randomInt(span) : 0);
}

// Bins of one kind within SAME_BIN_M of a point, nearest first.
async function nearBins(env, kind, lat, lon) {
  const m = SAME_BIN_M + 2;
  const dLat = m / 111000;
  const dLon = m / (111000 * Math.max(0.01, Math.cos((lat * Math.PI) / 180)));
  const { results } = await env.DB
    .prepare("SELECT id, lat, lon, uid, confirmed, root, created, ip, visible_at FROM bins WHERE kind = ? AND hidden_at IS NULL AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?")
    .bind(kind, lat - dLat, lat + dLat, lon - dLon, lon + dLon)
    .all();
  return results
    .map((b) => ({ ...b, d: distM(lat, lon, b.lat, b.lon) }))
    .filter((b) => b.d <= SAME_BIN_M)
    .sort((a, b) => a.d - b.d || a.id - b.id);
}

// "a": add a shared bin.
async function add(c, ev) {
  const kind = KINDS[ev.k];
  const lat = ev.la;
  const lon = ev.lo;
  if (!kind || !validCoord(lat, lon)) return BAD;
  const imprecise = ev.i === 1 || ev.i === true;
  if (overLimit(c, "add")) return LIMIT;
  if (far(c, lat, lon)) return FAR;

  const near = await nearBins(c.env, kind, lat, lon);
  let res;
  // The Kennung is only kept while a bin is unconfirmed.
  const own = near.find((b) => b.uid === c.uid);
  // Precise GPS: the nearest existing bin. Imprecise GPS never confirms, but
  // at a confirmed bin it must not create a duplicate either.
  const other = own ? null : imprecise ? near.find((b) => b.confirmed) : near[0];
  if (own) {
    // Same uid: no duplicate, answer with the existing entry. Back there with
    // precise GPS at least SELF_CONFIRM_S later: that confirms it (the bin
    // itself is old enough; the age of the Kennung does not matter).
    if (!own.confirmed && !imprecise && (c.trusted || c.now - own.created >= selfConfirmS(c.env))) {
      await confirm(c, own);
    }
    res = { s: own.id, f: own.confirmed ? 1 : 0 };
  } else if (other) {
    // Another uid with precise GPS confirms it - but not from the IP that
    // added it (2 Kennungen of one person) and not while the Kennung is new.
    if (!other.confirmed && othersConfirm(c, other)) {
      await confirm(c, other);
    }
    res = { s: other.id, f: other.confirmed ? 1 : 0 };
  } else {
    // New (or imprecise) contribution: own entry, unconfirmed unless the
    // Kennung is trusted and the GPS precise.
    const root = rootKey(lat, lon);
    const conf = c.trusted && !imprecise ? 1 : 0;
    const rc = conf ? null : await rootCounter(c, root);
    if (rc && rc.add >= envNum(c.env, "MAX_ROOT_ADDS", MAX_ROOT_ADDS)) {
      console.warn("ALARM root " + root + ": " + rc.add + " new unconfirmed bins today, add refused");
      return LIMIT;
    }
    const visibleAt = publishAt(c, c.now);
    // A bin confirmed at once is shown as unconfirmed first, like all others.
    // Kennung, IP hash and exact time are only kept while it is unconfirmed.
    const values = conf
      ? [lat, lon, kind, 1, "", imprecise ? 1 : 0, dayStart(c.now), root, publishAt(c, visibleAt), null, visibleAt]
      : [lat, lon, kind, 0, c.uid, imprecise ? 1 : 0, c.now, root, null, c.ipHash, visibleAt];
    const id = await insertBin(c, values);
    c.touched.add(root);
    if (rc) {
      rc.add++;
      rc.dAdd++;
    }
    res = { s: id, f: conf };
  }

  count(c, "add");
  return res;
}

// Inserts a bin under a random number: consecutive numbers would show which
// bins were added together. The range never overlaps the old consecutive
// numbers (below ID_MIN) and stays exact as a 32 bit float (ID_MAX).
async function insertBin(c, values) {
  for (let attempt = 0; ; attempt++) {
    const id = ID_MIN + randomInt(ID_MAX - ID_MIN + 1);
    try {
      await c.env.DB
        .prepare("INSERT INTO bins (id, lat, lon, kind, confirmed, uid, imprecise, created, root, confirmed_at, ip, visible_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
        .bind(id, ...values).run();
      return id;
    } catch (e) {
      if (attempt >= 3) throw e; // not a number collision
    }
  }
}

// A confirmation by another Kennung counts unless the Kennung is new or it
// comes from the IP that added the bin on the same day (the stored hash is
// daily and kept 1 day). Trusted Kennungen always count.
function othersConfirm(c, b) {
  if (c.trusted) return true;
  if (!c.mature) return false;
  return !b.ip || b.ip !== c.ipHash;
}

function selfConfirmS(env) {
  return envNum(env, "SELF_CONFIRM_S", SELF_CONFIRM_S);
}

// Confirms bin b (needs id, root, created, visible_at). From now on the
// server no longer needs to know who added it and when exactly: the Kennung
// and the IP hash are removed, the time is cut to the day. confirmed_at is
// when the layer starts to show it as confirmed (random delay).
async function confirm(c, b) {
  const shown = publishAt(c, Math.max(c.now, b.visible_at || 0));
  await c.env.DB
    .prepare("UPDATE bins SET confirmed = 1, confirmed_at = ?, uid = '', ip = NULL, created = ? WHERE id = ? AND confirmed = 0")
    .bind(shown, dayStart(b.created), b.id).run();
  b.confirmed = 1;
  c.touched.add(b.root);
}

// "r": report "Hier ist kein Mülleimer" for a shared (s > 0) or OSM (s = 0) bin.
// Hidden for everyone once 2 different Kennungen, both known long enough,
// from 2 different IPs (or on different days) reported it. A shared bin is only
// hidden (hidden_at), so it can be restored by hand; it is deleted after
// HIDDEN_DAYS. A hidden OSM bin comes back after HIDDEN_OSM_DAYS. The layer
// shows the change after a random delay (hidden_at / visible_at); for the
// server itself the bin is gone at once.
async function report(c, ev) {
  const db = c.env.DB;
  if (validId(ev.s)) {
    if (overLimit(c, "other")) return LIMIT;
    const bin = await db.prepare("SELECT lat, lon, root FROM bins WHERE id = ? AND hidden_at IS NULL").bind(ev.s).first();
    if (!bin) return OK; // already gone
    if (far(c, bin.lat, bin.lon)) return FAR;
    count(c, "other");
    const target = "s:" + ev.s;
    if ((await addReport(c, target)) && (await mayHide(c, bin.root))) {
      // The reports did their job; with them goes who reported.
      const [res] = await db.batch([
        db.prepare("UPDATE bins SET hidden_at = ?, uid = '', ip = NULL WHERE id = ? AND hidden_at IS NULL").bind(publishAt(c, c.now), ev.s),
        db.prepare("DELETE FROM reports WHERE target = ?").bind(target),
      ]);
      if (res.meta.changes) c.touched.add(bin.root);
    }
    return OK;
  }
  if (ev.s !== 0 && ev.s !== undefined) return BAD;

  // OSM bin, recognised by kind and coordinate rounded to 1e-5 degrees.
  const kind = KINDS[ev.k];
  if (!kind || !validCoord(ev.la, ev.lo)) return BAD;
  if (overLimit(c, "other")) return LIMIT;
  if (far(c, ev.la, ev.lo)) return FAR;
  count(c, "other");
  const lat5 = Math.round(ev.la * 1e5);
  const lon5 = Math.round(ev.lo * 1e5);
  const hidden = await db.prepare("SELECT 1 AS h FROM hidden_osm WHERE kind = ? AND lat5 = ? AND lon5 = ?").bind(kind, lat5, lon5).first();
  if (hidden) return OK; // already hidden, nothing more to keep
  const root = rootKey(lat5 / 1e5, lon5 / 1e5);
  const target = "o:" + kind + ":" + lat5 + ":" + lon5;
  if ((await addReport(c, target)) && (await mayHide(c, root))) {
    const [res] = await db.batch([
      db.prepare("INSERT OR IGNORE INTO hidden_osm (kind, lat5, lon5, root, created, visible_at) VALUES (?, ?, ?, ?, ?, ?)")
        .bind(kind, lat5, lon5, root, dayStart(c.now), publishAt(c, c.now)),
      db.prepare("DELETE FROM reports WHERE target = ?").bind(target),
    ]);
    if (res.meta.changes) c.touched.add(root);
  }
  return OK;
}

// Stores the report; true once 2 Kennungen from 2 IPs reported the target.
// A report is stored without the Kennung: only a keyed hash of target and
// Kennung (enough to count each Kennung once per target, but reports of one
// Kennung at different targets cannot be linked), the day, and from when it
// counts (a new Kennung does not count yet). Reports older than a day have
// no IP hash any more and count as another IP.
async function addReport(c, target) {
  const db = c.env.DB;
  const who = await sha256Hex("r|" + (c.env.IP_SALT || IP_SALT) + "|" + target + "|" + c.uid);
  const [, cnt] = await db.batch([
    db.prepare(
      "INSERT INTO reports (target, uid, created, ip, counts_from) VALUES (?, ?, ?, ?, ?) " +
      "ON CONFLICT (target, uid) DO UPDATE SET counts_from = MIN(COALESCE(counts_from, excluded.counts_from), excluded.counts_from)",
    ).bind(target, who, dayStart(c.now), c.ipHash, c.countsFrom),
    db.prepare("SELECT COUNT(*) AS nu, COUNT(DISTINCT ip) + SUM(ip IS NULL) AS ni FROM reports WHERE target = ? AND counts_from <= ?")
      .bind(target, c.now),
  ]);
  const r = cnt.results[0];
  return r.nu >= 2 && r.ni >= 2;
}

// At most MAX_ROOT_HIDES bins (shared and OSM) are hidden per root and day.
// Beyond that the report is kept, but the bin stays until a later report.
async function mayHide(c, root) {
  const rc = await rootCounter(c, root);
  if (rc.other >= envNum(c.env, "MAX_ROOT_HIDES", MAX_ROOT_HIDES)) {
    console.warn("ALARM root " + root + ": " + rc.other + " bins hidden today, not hiding more");
    return false;
  }
  rc.other++;
  rc.dOther++;
  return true;
}

// "f": disposal at a shared bin (or "Ist noch da – bestätigen") confirms it:
// a bin of another uid at once, an own bin at least SELF_CONFIRM_S after it
// was added. Answers {"ok":1,"f":0|1} with the resulting state.
async function confirmByDisposal(c, ev) {
  if (!validId(ev.s)) return BAD;
  if (overLimit(c, "other")) return LIMIT;
  const b = await c.env.DB
    .prepare("SELECT id, uid, confirmed, root, created, lat, lon, ip, visible_at FROM bins WHERE id = ? AND hidden_at IS NULL")
    .bind(ev.s).first();
  if (!b) return BAD;
  if (far(c, b.lat, b.lon)) return FAR;
  count(c, "other");
  const own = b.uid === c.uid;
  if (!b.confirmed && (own ? c.trusted || c.now - b.created >= selfConfirmS(c.env) : othersConfirm(c, b))) {
    await confirm(c, b);
  }
  return { ok: 1, f: b.confirmed ? 1 : 0 };
}

// "x": delete an own, still unconfirmed bin.
async function removeOwn(c, ev) {
  if (!validId(ev.s)) return BAD;
  if (overLimit(c, "other")) return LIMIT;
  count(c, "other");
  const b = await c.env.DB.prepare("SELECT uid, confirmed, root FROM bins WHERE id = ?").bind(ev.s).first();
  if (!b) return OK; // already gone
  if (b.uid !== c.uid || b.confirmed) return BAD;
  await c.env.DB.prepare("DELETE FROM bins WHERE id = ? AND uid = ? AND confirmed = 0").bind(ev.s, c.uid).run();
  c.touched.add(b.root);
  return OK;
}

// ------------------------------------------------- GET /api/v1/s/<ri>_<rj>

// The public layer: only what is published by now (visible_at), "confirmed"
// only from confirmed_at on, hidden bins until hidden_at. No Kennung, no
// time; the numbers are random and so is the order.
async function layer(env, ctx, url, now, ri, rj) {
  if (ri >= 180 / ROOT_DEG || rj >= 360 / ROOT_DEG) return badRequest("root");
  const root = ri + "_" + rj;
  const key = layerCacheKey(url.origin, root);
  const cache = caches.default;
  const hit = await cache.match(key);
  if (hit) return hit;

  const [bins, hidden] = await env.DB.batch([
    env.DB.prepare(
      "SELECT id, kind, (confirmed = 1 AND confirmed_at <= ?2) AS confirmed, lat, lon FROM bins " +
      "WHERE root = ?1 AND visible_at <= ?2 AND (hidden_at IS NULL OR hidden_at > ?2) ORDER BY id",
    ).bind(root, now),
    env.DB.prepare("SELECT kind, lat5, lon5 FROM hidden_osm WHERE root = ?1 AND visible_at <= ?2 ORDER BY kind, lat5, lon5").bind(root, now),
  ]);
  // SW corner of the root in 1e-5 degrees (integers, no rounding drift).
  const lat0 = ri * ROOT_UNITS - 90 * 1e5;
  const lon0 = rj * ROOT_UNITS - 180 * 1e5;
  const clamp = (v) => Math.min(ROOT_UNITS, Math.max(0, v));
  let b = "";
  for (const r of bins.results) {
    const dlat = clamp(Math.round(r.lat * 1e5) - lat0);
    const dlon = clamp(Math.round(r.lon * 1e5) - lon0);
    b += r.id + "," + r.kind + "," + (r.confirmed ? 1 : 0) + "," + dlat + "," + dlon + ";";
  }
  let h = "";
  for (const r of hidden.results) {
    h += r.kind + "," + clamp(r.lat5 - lat0) + "," + clamp(r.lon5 - lon0) + ";";
  }

  const resp = json({ b, h }, 200, {
    "Cache-Control": "public, max-age=" + LAYER_TTL,
    "Access-Control-Allow-Origin": "*",
  });
  ctx.waitUntil(cache.put(key, resp.clone()).catch(() => {}));
  return resp;
}

// ------------------------------------------------------- daily cleanup

async function cleanup(env) {
  const now = Math.floor(Date.now() / 1000);
  const today = utcDay(now);
  const db = env.DB;
  await hashOldReports(env, now);
  const res = await db.batch([
    db.prepare("DELETE FROM bins WHERE confirmed = 0 AND created < ?").bind(now - UNCONFIRMED_DAYS * DAY_S),
    db.prepare("DELETE FROM bins WHERE hidden_at < ?").bind(now - HIDDEN_DAYS * DAY_S),
    db.prepare("DELETE FROM reports WHERE created < ?").bind(now - REPORT_DAYS * DAY_S),
    db.prepare("DELETE FROM counters WHERE day < ?").bind(today),
    db.prepare("UPDATE bins SET ip = NULL WHERE ip IS NOT NULL AND created < ?").bind(now - IP_KEEP_S),
    db.prepare("UPDATE reports SET ip = NULL WHERE ip IS NOT NULL AND created < ?").bind(now - IP_KEEP_S),
    // Hidden OSM bins come back after HIDDEN_OSM_DAYS.
    db.prepare("DELETE FROM hidden_osm WHERE created < ?").bind(now - HIDDEN_OSM_DAYS * DAY_S),
    db.prepare("DELETE FROM uids WHERE last_seen < ?").bind(now - UID_KEEP_DAYS * DAY_S),
  ]);
  console.log("cleanup", JSON.stringify(res.map((r) => r.meta.changes)));
}

// Reports from before the Kennung was hashed (uid = the 32 hex Kennung):
// replace it by the keyed hash, as addReport stores it now.
async function hashOldReports(env, now) {
  const db = env.DB;
  const minAge = envNum(env, "UID_MIN_AGE_S", UID_MIN_AGE_S);
  const { results } = await db.prepare(
    "SELECT r.target, r.uid, r.created, u.first_seen, (SELECT 1 FROM trusted t WHERE t.uid = r.uid) AS trusted " +
    "FROM reports r LEFT JOIN uids u ON u.uid = r.uid WHERE length(r.uid) = 32 LIMIT 500",
  ).all();
  const stmts = [];
  for (const r of results) {
    const who = await sha256Hex("r|" + (env.IP_SALT || IP_SALT) + "|" + r.target + "|" + r.uid);
    const countsFrom = r.trusted ? 0 : (r.first_seen ?? dayStart(r.created) + DAY_S) + minAge;
    stmts.push(
      db.prepare("UPDATE OR IGNORE reports SET uid = ?, counts_from = ?, created = ? WHERE target = ? AND uid = ?")
        .bind(who, countsFrom, dayStart(r.created), r.target, r.uid),
      db.prepare("DELETE FROM reports WHERE target = ? AND uid = ?").bind(r.target, r.uid),
    );
  }
  if (stmts.length) await db.batch(stmts);
  if (results.length) console.log("cleanup: hashed " + results.length + " old reports");
}
