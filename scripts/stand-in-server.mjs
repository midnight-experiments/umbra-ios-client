#!/usr/bin/env node
// A stand-in UmbraDB server for the wallet's tests: it listens on 127.0.0.1 only, forwards every request to a real
// server (`--upstream`), records each request it received, and can change what the wallet sees in one way at a time.
// It only reads from the upstream server. Node 18 or later, no dependency.
//
//   node scripts/stand-in-server.mjs --upstream http://127.0.0.1:10540 --port 10901 --log requests.jsonl
//        [--pin [--hold-back-nullifiers K]] [--manifest-genesis HEX] [--fail-file NAME --fail-times K] [--gone-after N]
//
// --pin                 the latest manifest of each module stays the one read when the stand-in started (height H), so
//                       two wallets run one after the other read the same height. A file read with `If-Match` H's etag
//                       is answered with the file's bytes as they were at H (the files the wallet reads by range are
//                       append-only); another etag is answered `412`; a range past H's length `416`. The masks and the
//                       query routes name their height themselves and are forwarded as they are: once H leaves the real
//                       server's window (20 heights), they are refused `410 height-gone` by the real server. The core's
//                       ledger parameters route is answered with what it answered when the stand-in started.
// --hold-back-nullifiers K
//                       with --pin: the pinned `mod-shielded` manifest says `file/nullifiers` holds K entries fewer, with
//                       the etag of that shorter file, and the file is served to that length. Nothing else depends on
//                       the nullifier file's length at a sync, so the manifest is a coherent one of a height where the
//                       last K nullifiers were not spent yet: a wallet synced through it, then through a stand-in
//                       without it, reads those K entries as new.
// --alternate           with --hold-back-nullifiers: the latest `mod-shielded` manifest is the one held back at the 1st,
//                       3rd, 5th… request and the whole one at the 2nd, 4th…, and the nullifier file is served at the
//                       length of the etag a read names: two wallets that each sync twice, one after the other, both see
//                       the K entries arrive at their second sync.
// --manifest-genesis    every manifest is answered with this genesis instead of the real one.
// --fail-file NAME      the first K reads of `file/NAME` (any module) are answered `412`, as when the file moves on.
// --gone-after N        after N requests, every connection is closed without an answer, as when the server is gone.
//
// Each line of the log: { seq, method, path, status, bytesUp, bytesDown, range, ifMatch, note }.

import { createHash } from "node:crypto";
import { appendFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: {
    upstream: { type: "string", default: "http://127.0.0.1:10540" },
    port: { type: "string" },
    log: { type: "string" },
    pin: { type: "boolean", default: false },
    "manifest-genesis": { type: "string" },
    "fail-file": { type: "string" },
    "fail-times": { type: "string", default: "1" },
    "gone-after": { type: "string" },
    "hold-back-nullifiers": { type: "string" },
    alternate: { type: "boolean", default: false },
  },
});
if (values.port === undefined || values.log === undefined) {
  process.stderr.write("--port and --log are required\n");
  process.exit(2);
}
const upstream = values.upstream.replace(/\/+$/, "");
const port = Number(values.port);
if (!Number.isInteger(port) || port <= 10000 || port > 65535) {
  process.stderr.write("--port is a port above 10000\n");
  process.exit(2);
}
writeFileSync(values.log, "");

const MODULES = ["mod-shielded", "mod-dust"];
/** The pinned manifests: their text, and per name its etag and its length in bytes at that height. */
const pinned = new Map();
/** The ledger parameters route's answer when the stand-in started, with --pin. */
let pinnedParameters;
/** With --hold-back-nullifiers: the whole `mod-shielded` manifest, which --alternate serves every second time. */
let wholeShielded;
let shieldedManifests = 0;

function fileLength(module, manifest, name) {
  const entry = manifest[name];
  if (entry === undefined) return undefined;
  if (name === "paths" && module === "mod-shielded") return Math.floor(manifest.commitments.entries / 256) * 32;
  if (name === "paths" && module === "mod-dust") return Math.floor(entry.leaves / 256) * 32;
  if (name === "generation-paths") return undefined;
  if (typeof entry.fileBytes === "number" && typeof entry.entries === "number") return entry.fileBytes * entry.entries;
  return undefined;
}

if (values.pin) {
  for (const module of MODULES) {
    const response = await fetch(`${upstream}/${module}/manifest`);
    if (response.status !== 200) continue;
    let text = await response.text();
    const manifest = JSON.parse(text);
    const held = Number(values["hold-back-nullifiers"] ?? 0);
    if (module === "mod-shielded" && held > 0) {
      wholeShielded = { text, manifest: JSON.parse(text), height: manifest.height };
      const n = manifest.nullifiers;
      const length = (n.entries - held) * n.fileBytes;
      const file = await fetch(`${upstream}/${module}/file/nullifiers`, { headers: { range: `bytes=0-${length - 1}`, "if-match": `"${n.etag}"` } });
      const bytes = Buffer.from(await file.arrayBuffer());
      if (file.status !== 206 || bytes.length !== length) throw new Error(`the nullifier file's first ${length} bytes were answered ${file.status}, ${bytes.length} bytes`);
      n.entries -= held;
      n.etag = createHash("sha256").update(bytes).digest("hex");
      text = JSON.stringify(manifest);
      process.stdout.write(`holding back the last ${held} nullifier entries: ${n.entries} served\n`);
    }
    pinned.set(module, { text, manifest, height: manifest.height });
  }
  const parameters = await fetch(`${upstream}/core-ledger-parameters/v1/parameters`);
  if (parameters.status === 200) pinnedParameters = Buffer.from(await parameters.arrayBuffer());
  process.stdout.write(`pinned: ${[...pinned].map(([m, p]) => `${m} at ${p.height}`).join(", ")}\n`);
}

let seq = 0;
let failsLeft = Number(values["fail-times"]);
const goneAfter = values["gone-after"] === undefined ? Infinity : Number(values["gone-after"]);

function record(entry) {
  appendFileSync(values.log, `${JSON.stringify(entry)}\n`);
}

function withGenesis(text) {
  const genesis = values["manifest-genesis"];
  return genesis === undefined ? text : text.replace(/"genesis":"[0-9a-f]{64}"/, `"genesis":"${genesis}"`);
}

const server = createServer(async (req, res) => {
  const n = ++seq;
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  const body = Buffer.concat(chunks);
  const path = req.url ?? "/";
  const range = req.headers.range;
  const ifMatch = req.headers["if-match"];
  const log = { seq: n, method: req.method, path, status: 0, bytesUp: body.length, bytesDown: 0, range: range ?? null, ifMatch: ifMatch ?? null, note: null };
  const answer = (status, headers, bytes, note = null) => {
    res.writeHead(status, headers);
    res.end(bytes);
    record({ ...log, status, bytesDown: bytes.length, note });
  };
  if (n > goneAfter) {
    record({ ...log, note: "connection closed: the server is gone" });
    req.socket.destroy();
    return;
  }
  try {
    const module = MODULES.find((m) => path.startsWith(`/${m}/`));
    const manifestRoute = module !== undefined && (path === `/${module}/manifest` || /^\/[a-z-]+\/\d+\/manifest(\?|$)/.test(path));
    const file = module === undefined ? null : path.match(/^\/[a-z-]+\/file\/([a-z-]+)$/)?.[1] ?? null;
    if (file !== null && values["fail-file"] === file && failsLeft > 0) {
      failsLeft--;
      return answer(412, { "content-type": "application/json" }, Buffer.from('{"error":{"code":"precondition-failed","message":"the file moved on"}}'), "412 by the stand-in");
    }
    if (values.pin && module !== undefined && pinned.has(module) && path === `/${module}/manifest`) {
      let p = pinned.get(module);
      let note = `pinned at ${p.height}`;
      if (module === "mod-shielded" && values.alternate && wholeShielded !== undefined) {
        shieldedManifests++;
        if (shieldedManifests % 2 === 0) p = wholeShielded;
        note += shieldedManifests % 2 === 0 ? ", whole" : ", nullifiers held back";
      }
      return answer(200, { "content-type": "application/json" }, Buffer.from(withGenesis(p.text)), note);
    }
    if (values.pin && pinnedParameters !== undefined && path === "/core-ledger-parameters/v1/parameters") {
      return answer(200, { "content-type": "application/json" }, pinnedParameters, "pinned");
    }
    const headers = {};
    if (req.headers["content-type"] !== undefined) headers["content-type"] = req.headers["content-type"];
    if (range !== undefined) headers.range = range;
    if (ifMatch !== undefined) headers["if-match"] = ifMatch;
    if (values.pin && file !== null && pinned.has(module)) {
      let p = pinned.get(module);
      if (module === "mod-shielded" && wholeShielded !== undefined && ifMatch === `"${wholeShielded.manifest[file]?.etag}"`) p = wholeShielded;
      const etag = p.manifest[file]?.etag;
      const length = fileLength(module, p.manifest, file);
      if (ifMatch !== undefined && ifMatch !== `"${etag}"`) return answer(412, {}, Buffer.alloc(0), "412: not the pinned etag");
      const m = range === undefined ? null : range.match(/^bytes=(\d+)-(\d+)$/);
      if (length !== undefined && m !== null) {
        if (Number(m[1]) >= length) return answer(416, {}, Buffer.alloc(0), "416: past the pinned length");
        // The bytes as they were at the pinned height: the same range of the append-only file, read without If-Match.
        headers.range = `bytes=${m[1]}-${Math.min(Number(m[2]), length - 1)}`;
        delete headers["if-match"];
      }
    }
    const response = await fetch(`${upstream}${path}`, { method: req.method, headers, ...(body.length > 0 ? { body } : {}) });
    let bytes = Buffer.from(await response.arrayBuffer());
    if (manifestRoute && response.status === 200) bytes = Buffer.from(withGenesis(bytes.toString("utf8")));
    const out = {};
    for (const name of ["content-type", "content-range", "retry-after", "etag"]) {
      const value = response.headers.get(name);
      if (value !== null) out[name] = value;
    }
    answer(response.status, out, bytes);
  } catch (error) {
    answer(502, { "content-type": "application/json" }, Buffer.from(JSON.stringify({ error: { code: "stand-in", message: String(error) } })), "upstream failed");
  }
});

server.listen(port, "127.0.0.1", () => process.stdout.write(`stand-in on 127.0.0.1:${port}, upstream ${upstream}\n`));
const stop = () => server.close(() => process.exit(0));
process.on("SIGTERM", stop);
process.on("SIGINT", stop);
