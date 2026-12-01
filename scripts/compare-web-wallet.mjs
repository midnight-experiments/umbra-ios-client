#!/usr/bin/env node
// Compares a wallet's reading by `umbra-sync --out` with the web wallet's by `scripts/headless-sync.ts --out`, both
// `{ view, reports }`: the two must be at the same height, and then every coin (each field of `CoinView`: position,
// commitment, nullifier, type, nonce, value, spent, where spent, found at, path height, …), the balances, the counts,
// the tables, what is held and the ledger parameters must be equal; and, for each sync, the requests the server
// received, phase by phase: the same phases in the same order, and in each the same requests (method, route, status,
// bytes up, bytes down) in any order (the masks' blocks are downloaded six at a time). Times are not compared. Node 18
// or later, no dependency.
//
//   node scripts/compare-web-wallet.mjs [--view-only] <umbra-sync.json> <headless-sync.json> [<server log> <requests of umbra-sync>]
//
// --view-only compares the readings alone (a wallet's incremental sync with another's first sync, say).
//
// With the stand-in server's log (scripts/stand-in-server.mjs), whose first lines are umbra-sync's requests and the
// rest the web wallet's, the requests the server received are compared too: method, route, range, `If-Match`, status
// and bytes, in any order.
//
// Prints what was compared; exits 1 with every difference listed.

import { readFileSync } from "node:fs";

const viewOnly = process.argv.includes("--view-only");
const [swiftPath, webPath, serverLog, swiftCount] = process.argv.slice(2).filter((a) => a !== "--view-only");
if (swiftPath === undefined || webPath === undefined) {
  process.stderr.write("usage: compare-web-wallet.mjs <umbra-sync.json> <headless-sync.json>\n");
  process.exit(2);
}
const swift = JSON.parse(readFileSync(swiftPath, "utf8"));
const web = JSON.parse(readFileSync(webPath, "utf8"));
const differences = [];
const same = (a, b) => JSON.stringify(canonical(a)) === JSON.stringify(canonical(b));
function canonical(value) {
  if (Array.isArray(value)) return value.map(canonical);
  if (value !== null && typeof value === "object") return Object.fromEntries(Object.keys(value).sort().map((k) => [k, canonical(value[k])]));
  return value;
}
const check = (what, a, b) => {
  if (!same(a, b)) differences.push(`${what}: umbra-sync ${JSON.stringify(a)}, web wallet ${JSON.stringify(b)}`);
};

const [sv, wv] = [swift.view, web.view];
check("shielded height", sv.shielded.height, wv.shielded.height);
if (sv.shielded.height !== wv.shielded.height) {
  process.stdout.write(`NOT COMPARED: the readings are at heights ${sv.shielded.height} and ${wv.shielded.height}\n`);
  process.exit(1);
}
for (const key of ["walletId", "server", "network", "addresses", "genesis", "dust", "send", "tables", "held", "padding", "following", "socket", "parameters"]) {
  check(key, sv[key], wv[key]);
}
for (const key of ["height", "blockTime", "entries", "pending", "balances"]) check(`shielded.${key}`, sv.shielded[key], wv.shielded[key]);

const fields = new Set();
const byPosition = (coins) => new Map(coins.map((c) => [c.position, c]));
const [sc, wc] = [byPosition(sv.shielded.coins), byPosition(wv.shielded.coins)];
check("coin positions", [...sc.keys()], [...wc.keys()]);
for (const [position, a] of sc) {
  const b = wc.get(position);
  if (b === undefined) continue;
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) {
    fields.add(key);
    check(`coin ${position} ${key}`, a[key], b[key]);
  }
}
check("coins in order", sv.shielded.coins.map((c) => c.position), wv.shielded.coins.map((c) => c.position));

const requestKey = (r) => `${r.method} ${r.path} ${r.status} up ${r.bytesUp} down ${r.bytesDown}`;
let requests = 0;
if (!viewOnly) check("number of syncs", swift.reports.length, web.reports.length);
for (let i = 0; i < (viewOnly ? 0 : Math.min(swift.reports.length, web.reports.length)); i++) {
  const [a, b] = [swift.reports[i], web.reports[i]];
  check(`sync ${i + 1} kind`, a.kind, b.kind);
  check(`sync ${i + 1} error`, a.error ?? null, b.error ?? null);
  check(`sync ${i + 1} phases`, a.phases.map((p) => p.phase), b.phases.map((p) => p.phase));
  for (const key of ["requests", "calls", "bytesUp", "bytesDown"]) check(`sync ${i + 1} total ${key}`, a.totals[key], b.totals[key]);
  for (const [j, p] of a.phases.entries()) {
    const q = b.phases[j];
    if (q === undefined || q.phase !== p.phase) continue;
    for (const key of ["requests", "calls", "bytesUp", "bytesDown"]) check(`sync ${i + 1} ${p.phase} ${key}`, p[key], q[key]);
    const mine = a.requests.filter((r) => r.phase === p.phase).map(requestKey).sort();
    const theirs = b.requests.filter((r) => r.phase === p.phase).map(requestKey).sort();
    check(`sync ${i + 1} ${p.phase} requests`, mine, theirs);
    requests += mine.length;
  }
  check(`sync ${i + 1} shielded summary`, withoutTime(a.shielded), withoutTime(b.shielded));
}
function withoutTime(summary) {
  return summary === undefined ? null : summary;
}

let received = 0;
if (serverLog !== undefined) {
  const lines = readFileSync(serverLog, "utf8").split("\n").filter((l) => l !== "").map((l) => JSON.parse(l));
  const split = Number(swiftCount);
  const key = (r) => `${r.method} ${r.path} range ${r.range} if-match ${r.ifMatch} ${r.status} up ${r.bytesUp} down ${r.bytesDown}`;
  const [mine, theirs] = [lines.slice(0, split).map(key).sort(), lines.slice(split).map(key).sort()];
  check("requests the server received", mine, theirs);
  received = mine.length;
}

const coins = sv.shielded.coins;
process.stdout.write(
  `height ${sv.shielded.height}: ${coins.length} coins (${coins.filter((c) => c.spent).length} spent, ${coins.filter((c) => c.pathHeight !== undefined).length} with a path), ` +
    `fields compared ${[...fields].sort().join(", ")}; ${sv.shielded.balances.length} balances; ${swift.reports.length} sync(s), ${requests} requests compared phase by phase` +
    (serverLog === undefined ? "\n" : `; ${received} requests the server received compared\n`),
);
if (differences.length > 0) {
  process.stdout.write(`DIFFERENT (${differences.length}):\n${differences.map((d) => `  ${d}`).join("\n")}\n`);
  process.exit(1);
}
process.stdout.write("EQUAL\n");
