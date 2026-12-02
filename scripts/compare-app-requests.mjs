#!/usr/bin/env node
// Compares the requests of one of the app's syncs, as a server stand-in (`scripts/stand-in-server.mjs`) or the relay
// (`scripts/lan-relay.mjs`) recorded them, with the requests of one `umbra-sync` run (its `--out` JSON): the same
// routes as many times each, and for each PIR call the same padded counts (`counts=` in its path) and the same bytes up
// and down. A file or masks read is compared by its route and count only: its bytes follow the height, and the two runs
// read the chain a few heights apart. Node 18 or later, no dependency.
//
//   node scripts/compare-app-requests.mjs --log stand-in.jsonl [--segment LABEL] [--first-sync] --umbra-sync reading.json
//
// --segment LABEL   only the requests after the log's mark (a `MARK` line, from the stand-in's control route) whose note
//                   is LABEL, up to the next mark
// --first-sync      only the first sync of what is left: up to the second request for the server's height (the latest
//                   route of a `mod-shielded` file, a sync's or an update's first request), or the first WebSocket line
// Prints each route with its counts on both sides, and EQUAL or DIFFERENT; exits 1 when different.

import { readFileSync } from "node:fs";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: {
    log: { type: "string" },
    segment: { type: "string" },
    "first-sync": { type: "boolean", default: false },
    "umbra-sync": { type: "string" },
  },
});
if (values.log === undefined || values["umbra-sync"] === undefined) {
  process.stderr.write("--log and --umbra-sync are required\n");
  process.exit(2);
}

let lines = readFileSync(values.log, "utf8").split("\n").filter((l) => l.trim() !== "").map((l) => JSON.parse(l));
if (values.segment !== undefined) {
  const start = lines.findIndex((l) => l.method === "MARK" && l.note === values.segment);
  if (start < 0) {
    process.stderr.write(`no mark "${values.segment}" in the log\n`);
    process.exit(2);
  }
  const next = lines.findIndex((l, i) => i > start && l.method === "MARK");
  lines = lines.slice(start + 1, next < 0 ? undefined : next);
}
// HTTP requests only: not the stand-in's marks, holds, control routes or socket frames.
let app = lines.filter((l) => (l.method === "GET" || l.method === "POST" || l.method === "WS") && !l.path.startsWith("/__stand-in/"));
if (values["first-sync"]) {
  const heights = app.map((l, i) => [l, i]).filter(([l]) => l.method === "GET" && /^\/mod-shielded\/file\/[a-z-]+$/.test(l.path)).map(([, i]) => i);
  const ws = app.findIndex((l) => l.method === "WS");
  const ends = [heights.length > 1 ? heights[1] : -1, ws].filter((i) => i >= 0);
  if (ends.length > 0) app = app.slice(0, Math.min(...ends));
}
app = app.filter((l) => l.method !== "WS");

const reading = JSON.parse(readFileSync(values["umbra-sync"], "utf8"));
const theirs = reading.reports[0].requests;

/** A route without its height and genesis: `POST mod-shielded/H/query/commitments?counts=1`. */
function route(method, path) {
  const [p, query = ""] = path.replace(/^\//, "").split("?");
  const kept = query.split("&").filter((q) => q.startsWith("counts="));
  return `${method} ${p.replace(/\/\d+\//, "/H/")}${kept.length > 0 ? `?${kept.join("&")}` : ""}`;
}

function tally(requests) {
  const out = new Map();
  for (const r of requests) {
    const key = route(r.method, r.path);
    const entry = out.get(key) ?? { n: 0, up: [], down: [] };
    entry.n++;
    entry.up.push(r.bytesUp);
    entry.down.push(r.bytesDown);
    out.set(key, entry);
  }
  return out;
}

const mine = tally(app);
const other = tally(theirs);
let different = 0;
const keys = [...new Set([...mine.keys(), ...other.keys()])].sort();
const sorted = (a) => [...a].sort((x, y) => x - y).join(",");
process.stdout.write(`${"route".padEnd(66)} ${"app".padStart(4)} ${"umbra-sync".padStart(10)}  bytes up / down (PIR calls)\n`);
for (const key of keys) {
  const a = mine.get(key) ?? { n: 0, up: [], down: [] };
  const b = other.get(key) ?? { n: 0, up: [], down: [] };
  const call = key.startsWith("POST ");
  let same = a.n === b.n;
  let bytes = "";
  if (call) {
    same = same && sorted(a.up) === sorted(b.up) && sorted(a.down) === sorted(b.down);
    bytes = `app ${sorted(a.up)} / ${sorted(a.down)}; umbra-sync ${sorted(b.up)} / ${sorted(b.down)}`;
  }
  if (!same) different++;
  process.stdout.write(`${key.padEnd(66)} ${String(a.n).padStart(4)} ${String(b.n).padStart(10)}  ${same ? "" : "DIFFERENT "}${bytes}\n`);
}
const total = (rs, k) => rs.reduce((s, r) => s + r[k], 0);
process.stdout.write(`requests: app ${app.length}, umbra-sync ${theirs.length}; bytes up: app ${total(app, "bytesUp")}, umbra-sync ${total(theirs, "bytesUp")}; `
  + `bytes down: app ${total(app, "bytesDown")}, umbra-sync ${total(theirs, "bytesDown")}\n`);
process.stdout.write(different === 0 ? "EQUAL: the same routes as many times each, and the same PIR calls\n" : `DIFFERENT: ${different} route(s)\n`);
process.exit(different === 0 ? 0 : 1);
