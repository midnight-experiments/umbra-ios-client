#!/usr/bin/env node
// Compares a wallet's reading by `umbra-sync --out` with the web wallet's by `scripts/headless-sync.ts --out`, both
// `{ view, reports }`: the two must be at the same height, and then every coin (each field of `CoinView`: position,
// commitment, nullifier, type, nonce, value, spent, where spent, found at, path height, …), the balances, the counts,
// the tables, what is held and the ledger parameters must be equal; the Dust part at the same height, every chain
// (each field of `ChainView`: index, positions, steps, status, Night value and spent time, the last coin's fields and
// commitment, path heights) and the candidates pending; and, for each sync, the requests the server received, phase by
// phase: the same phases in the same order, and in each the same requests (method, route, status, bytes up, bytes
// down) in any order (the masks' blocks are downloaded six at a time), and the two modules' summaries. Times are not
// compared. Node 18 or later, no dependency.
//
// What the Dust is worth depends on the time it is valued at (`dust.at`): the balance and each chain's `value` and
// `perSecond` are compared directly when both readings are valued at the same time, and otherwise against a valuation
// of the web wallet's chains made with its own functions at umbra-sync's time (`--valuation`, written by
// scripts/dust-value-at.mts, whose own check must hold). `--at-view` is a second view of umbra-sync's wallet, valued at
// another time the valuation also holds. Without either, differing times are a difference.
//
//   node scripts/compare-web-wallet.mjs [--view-only] [--valuation FILE] [--at-view FILE] <umbra-sync.json> <headless-sync.json>
//        [<server log> <requests of umbra-sync>]
//
// --view-only compares the readings alone (a wallet's incremental sync with another's first sync, say).
//
// With the stand-in server's log (scripts/stand-in-server.mjs), whose first lines are umbra-sync's requests and the
// rest the web wallet's, the requests the server received are compared too: method, route, range, `If-Match`, status
// and bytes, in any order.
//
// Prints what was compared; exits 1 with every difference listed.

import { readFileSync } from "node:fs";

const flags = { "--view-only": false, "--valuation": undefined, "--at-view": undefined };
const positional = [];
for (let i = 2; i < process.argv.length; i++) {
  const a = process.argv[i];
  if (a === "--view-only") flags[a] = true;
  else if (a === "--valuation" || a === "--at-view") flags[a] = process.argv[++i];
  else positional.push(a);
}
const viewOnly = flags["--view-only"];
const [swiftPath, webPath, serverLog, swiftCount] = positional;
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
for (const key of ["walletId", "server", "network", "addresses", "genesis", "send", "tables", "held", "padding", "following", "socket", "parameters"]) {
  check(key, sv[key], wv[key]);
}

// The Dust part: its height, then every chain's fields that do not depend on the time, then what the chains are worth.
const [sd, wd] = [sv.dust, wv.dust];
const valued = [];
if (sd === null || wd === null || sd === undefined || wd === undefined) {
  check("dust", sd ?? null, wd ?? null);
} else if (sd.height !== wd.height) {
  check("dust height", sd.height, wd.height);
} else {
  for (const key of ["blockTime", "eraFirstHeight", "pending"]) check(`dust.${key}`, sd[key], wd[key]);
  check("dust chains in order", sd.chains.map((c) => c.index), wd.chains.map((c) => c.index));
  const timed = new Set(["value", "perSecond"]);
  const byIndex = new Map(wd.chains.map((c) => [c.index, c]));
  for (const a of sd.chains) {
    const b = byIndex.get(a.index);
    if (b === undefined) continue;
    for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) if (!timed.has(key)) check(`dust chain ${a.index} ${key}`, a[key], b[key]);
  }
  const valuation = flags["--valuation"] === undefined ? undefined : JSON.parse(readFileSync(flags["--valuation"], "utf8"));
  if (valuation !== undefined && !valuation.check.equal) differences.push(`the valuation does not give the web wallet's own values: ${valuation.check.differences.join("; ")}`);
  const compareValues = (what, view) => {
    let theirs;
    if (view.at === wd.at) theirs = { balance: wd.balance, chains: wd.chains };
    else theirs = valuation?.times.find((t) => t.at === view.at);
    if (theirs === undefined) {
      differences.push(`${what}: valued at ${view.at}, and the web wallet's reading at ${wd.at} with no valuation at that time`);
      return;
    }
    check(`${what} balance at ${view.at}`, view.balance, theirs.balance);
    const values = new Map(theirs.chains.map((c) => [c.index, c]));
    for (const c of view.chains) {
      check(`${what} chain ${c.index} value at ${view.at}`, c.value, values.get(c.index)?.value);
      check(`${what} chain ${c.index} perSecond at ${view.at}`, c.perSecond, values.get(c.index)?.perSecond);
    }
    valued.push(`${view.balance} at ${view.at}`);
  };
  compareValues("dust", sd);
  if (flags["--at-view"] !== undefined) {
    // A view made again from what umbra-sync stored: the same chains, valued at another time.
    const other = JSON.parse(readFileSync(flags["--at-view"], "utf8")).view.dust;
    check("dust chains of the second view", other.chains.map((c) => c.index), sd.chains.map((c) => c.index));
    for (const [j, a] of other.chains.entries()) {
      const b = sd.chains[j];
      if (b === undefined) continue;
      for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) if (!timed.has(key)) check(`dust chain ${a.index} ${key} in the second view`, a[key], b[key]);
    }
    compareValues("dust (second view)", other);
  }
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
  check(`sync ${i + 1} dust summary`, withoutTime(a.dust), withoutTime(b.dust));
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
const dustLine =
  sd === null || sd === undefined
    ? "no Dust part"
    : `dust at ${sd.height}: ${sd.chains.length} chains (steps ${sd.chains.map((c) => c.steps).join(", ") || "none"}; statuses ${[...new Set(sd.chains.map((c) => c.status))].join(", ") || "none"}), ` +
      `${sd.pending} pending, balance ${valued.join(" and ") || "not compared"}`;
process.stdout.write(
  `height ${sv.shielded.height}: ${coins.length} coins (${coins.filter((c) => c.spent).length} spent, ${coins.filter((c) => c.pathHeight !== undefined).length} with a path), ` +
    `fields compared ${[...fields].sort().join(", ")}; ${sv.shielded.balances.length} balances; ${dustLine}; ${swift.reports.length} sync(s), ${requests} requests compared phase by phase` +
    (serverLog === undefined ? "\n" : `; ${received} requests the server received compared\n`),
);
if (differences.length > 0) {
  process.stdout.write(`DIFFERENT (${differences.length}):\n${differences.map((d) => `  ${d}`).join("\n")}\n`);
  process.exit(1);
}
process.stdout.write("EQUAL\n");
