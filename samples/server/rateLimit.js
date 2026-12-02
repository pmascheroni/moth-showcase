// Best-effort rate limiting. Serverless instances don't share memory, so
// this bounds bursts against one instance rather than global volume — the
// platform firewall is the real ceiling — but it still turns a brute-force
// loop into a trickle. On Vercel the edge sets x-real-ip; anywhere else only
// the socket address is trusted.
//
// `envKey` names a variable that overrides `max` (the tests set it low);
// `keyFor` picks the bucket — the caller's address by default, or the
// account behind a session for the routes that run after it.

function clientIp(req) {
  return (process.env.VERCEL && req.get("x-real-ip")) || req.socket?.remoteAddress || "unknown";
}

function rateLimit({ windowMs, max, envKey, keyFor = clientIp }) {
  const hits = new Map();
  return (req, res, next) => {
    const limit = Number(process.env[envKey] || max);
    const now = Date.now();
    const key = keyFor(req);
    let entry = hits.get(key);
    if (!entry || entry.resetAt <= now) {
      entry = { count: 0, resetAt: now + windowMs };
      hits.set(key, entry);
    }
    entry.count += 1;
    // Bound the map by dropping expired windows first. The old `hits.clear()`
    // reset every counter, the caller's included, so spraying ten thousand
    // addresses emptied the attacker's own bucket; now only a flood of live
    // keys inside one window costs anyone else their count, and never this
    // request's.
    if (hits.size > 10_000) {
      for (const [k, v] of hits) if (v.resetAt <= now) hits.delete(k);
      if (hits.size > 10_000) {
        for (const k of hits.keys()) {
          if (k !== key) hits.delete(k);
          if (hits.size <= 5_000) break;
        }
      }
    }
    if (entry.count > limit) {
      res.set("Retry-After", String(Math.ceil((entry.resetAt - now) / 1000)));
      return res.status(429).json({ error: "too many requests" });
    }
    next();
  };
}

/// A per-account bucket, for a limiter that runs after the session check.
const perAccount = (req) => `user:${req.userId}`;

module.exports = { rateLimit, clientIp, perAccount };
