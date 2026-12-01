// The web wallet's own answer for the following of new heights: its class `Follow` (`src/wallet.ts`), driven in Node
// with made-up frames through a stand-in socket, for `Tests/UmbraWalletTests/FollowTests.swift` to replay in Swift and
// compare, step for step. The web wallet has no test of `Follow`; its clone is only read.
//
//   cd <web wallet clone> && TMPDIR=<scratch> node --import tsx <this repository>/scripts/follow-web-wallet.mts \
//     <web wallet clone> <UmbraDB server> <this repository>/Tests/UmbraWalletTests/Fixtures/follow-web-wallet.json
//
// Each case opens the wallet of the BIP-39 test phrase of 32 zero bytes of entropy (public: "abandon" 23 times, then
// "art") with its storage in memory, sets what its files hold (made-up counts, and coins or Dust chains where a case
// needs them), and follows: the web wallet's `Wallet.follow`, its socket the stand-in's (`platform.openSocket`). The
// steps are the socket's events (it opens, a frame arrives, the server closes it), the web wallet's own syncs (a sync
// starts when `Follow` asks for one; its requests are held until a step fails it or lets it pass), Stop and a new
// follow. After each step the script records what `Follow` shows (the socket's record without its times, the
// following's status), what the wallet holds (counts, candidates, the coins' spent entries, the chains' records, the
// spend entries), the texts the wallet sent on the socket, the sockets opened and the syncs started.
//
// The one case whose sync passes reads the UmbraDB server given (a first sync of the test phrase, about 5 MB): at the
// sync's last request (the ledger parameters, after both modules synced), it records the heights and the counts the
// sync reached and delivers that case's last frames, at heights after them, so they wait for the sync's end. Swift
// replays it with a stand-in sync that reaches the same heights and counts.
//
// The frames' entries are public chain data or made up: the test phrase's one shielded coin's entry of
// `file/commitments` (read from the server) and its nullifier's 7 bytes, the first 4 bytes of its Dust public key, a
// change log entry and a spend chunk made with UmbraDB's own encoders. Nothing secret is read or written.
//
// The web wallet's `view()` values the Dust with the manifest's parameters, which a made-up state has not: the record
// is read with the Dust half set aside for the call (`Follow` does not read it there).

import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [web, server, out] = process.argv.slice(2);
if (web === undefined || server === undefined || out === undefined) {
  process.stderr.write("usage: follow-web-wallet.mts <web wallet clone> <UmbraDB server> <fixture.json>\n");
  process.exit(2);
}
const load = (path: string) => import(pathToFileURL(join(web, path)).href);
const { Wallet } = await load("src/wallet.ts");
const { keysFromSecret } = await load("src/keys.ts");
const { nodePlatform } = await load("src/platform/node.ts");
const { MemoryStorage } = await load("src/storage/storage.ts");
const lib = await load("src/lib/umbradb.ts");
const { execFileSync } = await import("node:child_process");

const PHRASE = `${"abandon ".repeat(23)}art`;
const hex = (b: Uint8Array): string => Buffer.from(b).toString("hex");
const fromHex = (h: string): Uint8Array => new Uint8Array(Buffer.from(h, "hex"));
const tick = (): Promise<void> => new Promise((resolve) => setImmediate(resolve));
const sleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));
const settle = async (): Promise<void> => {
  for (let i = 0; i < 5; i++) await tick();
};

// The test phrase's shielded coin, read from the server: its entry of file/commitments and its nullifier.
const base = server.replace(/\/+$/, "");
const COIN_POSITION = 69_310;
const COIN_NULLIFIER = "42387e361e52f2da59608c1efa2cc70f86245083f1c9e01812e5910cd880f9a9";
const manifest = (await (await fetch(`${base}/mod-shielded/manifest`)).json()) as { commitments: { etag: string } };
const entryAnswer = await fetch(`${base}/mod-shielded/file/commitments`, {
  headers: { range: `bytes=${COIN_POSITION * 36}-${COIN_POSITION * 36 + 35}`, "if-match": `"${manifest.commitments.etag}"` },
});
if (entryAnswer.status !== 206) throw new Error(`file/commitments answered ${entryAnswer.status}`);
const COIN_ENTRY = hex(new Uint8Array(await entryAnswer.arrayBuffer()));
const NULLIFIER_ENTRY = COIN_NULLIFIER.slice(0, 14);

// Everything the cases share: the platform, whose fetch the steps hold, fail or let through, and whose socket is a
// stand-in.
type Mode = "hold" | "fail" | "real";
let mode: Mode = "hold";
let held: (() => void)[] = [];
let atParameters: (() => void) | undefined;
async function controlledFetch(input: RequestInfo | URL, init?: RequestInit): Promise<Response> {
  const url = String(input instanceof Request ? input.url : input);
  if (mode === "real") {
    if (url.includes("core-ledger-parameters") && atParameters !== undefined) {
      const hook = atParameters;
      atParameters = undefined;
      hook();
    }
    return fetch(input, init);
  }
  if (mode === "hold") await new Promise<void>((resolve) => held.push(resolve));
  if (mode === "fail") throw new TypeError("fetch failed: refused by the test's stand-in");
  return controlledFetch(input, init);
}
const release = (): void => {
  const waiting = held;
  held = [];
  for (const resolve of waiting) resolve();
};

class StandInSocket {
  onopen: ((event: unknown) => void) | null = null;
  onmessage: ((event: { data: unknown }) => void) | null = null;
  onclose: ((event: unknown) => void) | null = null;
  onerror: ((event: unknown) => void) | null = null;
  closed = false;
  constructor(readonly url: string) {}
  send(data: string): void {
    sent.push(String(data));
  }
  close(): void {
    if (this.closed) return;
    this.closed = true;
    queueMicrotask(() => this.onclose?.({}));
  }
}
let sent: string[] = [];
let sockets: StandInSocket[] = [];

const platform = await nodePlatform({ storage: new MemoryStorage(), fetch: controlledFetch });
const keys = await keysFromSecret(platform.ledger, platform.kernel, PHRASE);
const OWNER_PREFIX = hex(lib.dustKeyBytes(keys.dustPublicKey).subarray(0, 4));
const chainRecord = (await import("node:fs")).readFileSync(join(web, "vendor/umbradb/test/private-sync/vectors/first-coins/records.json"), "utf8");
const CHAIN_RECORD = (JSON.parse(chainRecord) as { firstCoins: { record: string }[] }).firstCoins[0]!.record;

interface Setup {
  shielded?: { height: number; start: [number, number]; scanned: number; coins?: { position: number; nullifier: string; spentEntries: number[] }[] };
  dust?: { height: number; start: [number, number]; scanned: number; changesHeld: number | null; chains?: { index: number; record: string }[] };
}

/** A height frame of messages, as the server writes it. */
function heightFrame(height: number, messages: { topic: string; height: number; entries: Record<string, string> }[]): string {
  return JSON.stringify({ type: "height", height: String(height + 1), hash: `0x${"ab".repeat(32)}`, messages: messages.map((m) => ({ topic: m.topic, value: { height: m.height, entries: m.entries } })) });
}
const SHIELDED = "mod-shielded.generations";
const DUST = "mod-dust.generations";
const empty = { shielded: { commitments: "", nullifiers: "" }, dust: { "first-coins": "", "first-coins-changes": "", spends: "" } };
const both = (height: number, shielded = empty.shielded as Record<string, string>, dust = empty.dust as Record<string, string>) =>
  heightFrame(height, [
    { topic: SHIELDED, height, entries: shielded },
    { topic: DUST, height, entries: dust },
  ]);
const subscribed = (height: number): string => JSON.stringify({ type: "subscribed", topics: [SHIELDED, DUST], height: String(height) });
const spendChunk = (first: number, height: number, count: number): string =>
  hex(lib.encodeSpendChunk(first, height, Array.from({ length: count }, (_, i) => lib.spendEntryOf(fromHex(`${(i + 1).toString(16).padStart(2, "0")}`.repeat(32)), 1_764_547_200 + i, 1000n + BigInt(i), 900_000 + i))));

type Step =
  | { do: "open" }
  | { do: "frame"; raw: string }
  | { do: "close" }
  | { do: "wait"; ms: number }
  | { do: "syncFails" }
  | { do: "syncPasses"; frames: (reached: { shielded: number; dust: number; spendsHeld: number }) => string[] }
  | { do: "stop" }
  | { do: "follow"; everyHeights: number };

interface Case {
  readonly name: string;
  readonly everyHeights: number;
  readonly setup: Setup;
  readonly steps: Step[];
}

const changeOf = (index: number, seconds: bigint): string => hex(lib.firstCoinChange(index, seconds));

const cases: Case[] = [
  {
    name: "frames in order, a height already held, an unreadable frame, a skipped height",
    everyHeights: 1000,
    setup: {
      shielded: { height: 1000, start: [76_098, 50_000], scanned: 76_098, coins: [{ position: COIN_POSITION, nullifier: COIN_NULLIFIER, spentEntries: [] }] },
      dust: { height: 1000, start: [4093, 300_000], scanned: 300_000, changesHeld: 70, chains: [{ index: 299_990, record: CHAIN_RECORD }] },
    },
    steps: [
      { do: "open" },
      { do: "frame", raw: JSON.stringify({ type: "note", what: "a frame of a type the wallet does not know" }) },
      {
        do: "frame",
        raw: both(
          1001,
          { commitments: COIN_ENTRY, nullifiers: "" },
          { "first-coins": `${OWNER_PREFIX}00000000`, "first-coins-changes": changeOf(299_990, 1_764_547_200n), spends: spendChunk(4093, 1001, 5) },
        ),
      },
      { do: "frame", raw: both(1002, { commitments: "", nullifiers: `${NULLIFIER_ENTRY}00000000000000` }, { "first-coins": "", "first-coins-changes": changeOf(12, 1_764_547_300n), spends: "" }) },
      { do: "frame", raw: both(1002, { commitments: COIN_ENTRY, nullifiers: NULLIFIER_ENTRY }) },
      { do: "frame", raw: "not json {" },
      { do: "frame", raw: both(1004) },
      { do: "frame", raw: both(1005, { commitments: COIN_ENTRY, nullifiers: "" }) },
      { do: "frame", raw: heightFrame(1005, [{ topic: "mod-other.generations", height: 1005, entries: { things: "00" } }]) },
      { do: "frame", raw: JSON.stringify({ type: "height", height: "1007", messages: [] }) },
      { do: "frame", raw: both(1006, { commitments: COIN_ENTRY.repeat(60), nullifiers: "" }) },
      { do: "frame", raw: JSON.stringify([1, 2, 3]) },
    ],
  },
  {
    name: "a spend chunk that does not start at the next entry is a gap; the Dust files after it",
    everyHeights: 1000,
    setup: {
      shielded: { height: 1500, start: [10, 10], scanned: 10 },
      dust: { height: 1500, start: [8192, 100], scanned: 100, changesHeld: null },
    },
    steps: [
      { do: "open" },
      { do: "frame", raw: both(1501, empty.shielded, { "first-coins": `${OWNER_PREFIX}`, "first-coins-changes": "", spends: spendChunk(8200, 1501, 3) }) },
      { do: "frame", raw: both(1502, empty.shielded, { "first-coins": "", "first-coins-changes": "", spends: spendChunk(8192, 1502, 2) }) },
      { do: "frame", raw: both(1502) },
    ],
  },
  {
    name: "frames during a sync, the sync fails; a sync at every height",
    everyHeights: 0,
    setup: { shielded: { height: 2000, start: [0, 0], scanned: 0 }, dust: { height: 2000, start: [0, 0], scanned: 0, changesHeld: 0 } },
    steps: [
      { do: "open" },
      { do: "frame", raw: subscribed(1999) },
      { do: "frame", raw: both(2001) },
      { do: "frame", raw: both(2002) },
      { do: "syncFails" },
      { do: "frame", raw: both(2003) },
      { do: "syncFails" },
      { do: "frame", raw: subscribed(2003) },
      { do: "syncFails" },
    ],
  },
  {
    name: "the schedule: a sync every 3 heights",
    everyHeights: 3,
    setup: { shielded: { height: 3000, start: [0, 0], scanned: 0 }, dust: { height: 3000, start: [0, 0], scanned: 0, changesHeld: 0 } },
    steps: [
      { do: "open" },
      { do: "frame", raw: both(3001) },
      { do: "frame", raw: both(3002) },
      { do: "frame", raw: both(3003) },
      { do: "frame", raw: both(3004) },
      { do: "frame", raw: both(3005) },
      { do: "frame", raw: both(3006) },
      { do: "syncFails" },
      { do: "frame", raw: both(3007) },
    ],
  },
  {
    name: "frames during a sync that passes, against the server",
    everyHeights: 1000,
    setup: {},
    steps: [
      { do: "open" },
      { do: "frame", raw: subscribed(5) },
      { do: "frame", raw: both(6) },
      {
        do: "syncPasses",
        frames: (r) => [
          heightFrame(r.shielded, [
            { topic: SHIELDED, height: r.shielded, entries: empty.shielded },
            { topic: DUST, height: r.dust, entries: empty.dust },
          ]),
          heightFrame(r.shielded + 1, [
            { topic: SHIELDED, height: r.shielded + 1, entries: { commitments: COIN_ENTRY, nullifiers: `${NULLIFIER_ENTRY}${NULLIFIER_ENTRY}` } },
            { topic: DUST, height: r.dust + 1, entries: { "first-coins": `00000000${OWNER_PREFIX}`, "first-coins-changes": "", spends: spendChunk(r.spendsHeld, r.dust + 1, 2) } },
          ]),
          heightFrame(r.shielded + 3, [
            { topic: SHIELDED, height: r.shielded + 3, entries: empty.shielded },
            { topic: DUST, height: r.dust + 3, entries: empty.dust },
          ]),
        ],
      },
      { do: "frame", raw: both(7) },
    ],
  },
  {
    name: "Stop, then follow again",
    everyHeights: 2,
    setup: { shielded: { height: 4000, start: [0, 0], scanned: 0 }, dust: { height: 4000, start: [0, 0], scanned: 0, changesHeld: 0 } },
    steps: [
      { do: "open" },
      { do: "frame", raw: both(4001) },
      { do: "stop" },
      { do: "follow", everyHeights: 5 },
      { do: "open" },
      { do: "frame", raw: both(4001) },
      { do: "frame", raw: both(4002) },
    ],
  },
  {
    name: "the server closes the socket: another opens 3 seconds later",
    everyHeights: 1000,
    setup: { shielded: { height: 5000, start: [0, 0], scanned: 0 }, dust: { height: 5000, start: [0, 0], scanned: 0, changesHeld: 0 } },
    steps: [
      { do: "open" },
      { do: "frame", raw: both(5001) },
      { do: "close" },
      { do: "wait", ms: 2500 },
      { do: "wait", ms: 800 },
      { do: "open" },
      { do: "frame", raw: both(5003) },
    ],
  },
];

// The state the cases start from, written into the web wallet's halves as its syncs would leave them.
function apply(wallet: any, setup: Setup): void {
  if (setup.shielded !== undefined) {
    const s = setup.shielded;
    wallet.shielded.state.manifest = { height: s.height, names: {} };
    wallet.shielded.state.start = [...s.start];
    wallet.shielded.state.scanned = s.scanned;
    wallet.shielded.state.coins = (s.coins ?? []).map((c) => ({ position: c.position, commitment: "00".repeat(32), nonce: "00".repeat(32), type: "00".repeat(32), value: 0n, nullifier: c.nullifier, foundAt: s.height, spentEntries: [...c.spentEntries] }));
  }
  if (setup.dust !== undefined) {
    const d = setup.dust;
    wallet.dust.state.manifest = { height: d.height, names: {} };
    wallet.dust.state.start = [...d.start];
    wallet.dust.spends = { first: d.start[0], prefixes: new Uint32Array(0), declaredTimes: new Float64Array(0), positions: new Float64Array(0), fees: [] };
    wallet.dust.state.scanned = d.scanned;
    wallet.dust.state.changesHeld = d.changesHeld ?? undefined;
    wallet.dust.state.chains = (d.chains ?? []).map((c) => ({ index: c.index, record: fromHex(c.record) }));
  }
}

function holdings(wallet: any) {
  const s = wallet.shielded;
  const d = wallet.dust;
  return {
    shielded: {
      commitmentsHeld: s.commitmentsHeld,
      nullifiersHeld: s.nullifiersHeld,
      scanned: s.state.scanned,
      candidates: s.state.candidates.map((c: { position: number }) => c.position),
      coins: s.state.coins.map((c: { position: number; nullifier: string; spentEntries: number[] }) => ({ position: c.position, nullifier: c.nullifier, spentEntries: [...c.spentEntries] })),
    },
    dust: {
      mapHeld: d.mapHeld,
      scanned: d.state.scanned,
      candidates: d.state.candidates.map((c: { index: number }) => c.index),
      changesHeld: d.state.changesHeld ?? null,
      chains: d.state.chains.map((c: { index: number; record: Uint8Array }) => ({ index: c.index, record: hex(c.record) })),
      spendsHeld: d.spendsHeld,
    },
  };
}

function record(wallet: any, syncs: number) {
  // The view without the Dust half: its valuation needs a manifest's parameters, which a made-up state has not.
  const dust = wallet.dust;
  wallet.dust = undefined;
  let view;
  try {
    view = wallet.view();
  } finally {
    wallet.dust = dust;
  }
  const socket = view.socket === null ? null : { ...view.socket, since: undefined, log: view.socket.log.map((f: any) => ({ type: f.type, bytes: f.bytes, height: f.height, messages: f.messages.map((m: any) => ({ topic: m.topic, height: m.height, entries: Object.entries(m.entries), outcome: m.outcome })) })) };
  if (socket !== null) delete socket.since;
  return { socket, following: view.following, wallet: holdings(wallet), sent: [...sent], sockets: sockets.length, syncs, syncing: wallet.syncing };
}

const results = [];
for (const c of cases) {
  sent = [];
  sockets = [];
  mode = "hold";
  held = [];
  const casePlatform = { ...platform, storage: new MemoryStorage(), openSocket: (url: string) => {
    const socket = new StandInSocket(url);
    sockets.push(socket);
    return socket;
  } };
  const wallet: any = await Wallet.withKeys(casePlatform, server, keys, {});
  apply(wallet, c.setup);
  let syncs = 0;
  const sync = wallet.sync.bind(wallet);
  wallet.sync = (...args: unknown[]) => {
    if (!wallet.syncing) syncs++;
    return sync(...args);
  };
  wallet.follow(c.everyHeights, () => undefined);
  const steps = [];
  const current = (): StandInSocket => sockets[sockets.length - 1]!;
  for (const step of c.steps) {
    const done: Record<string, unknown> = { do: step.do };
    switch (step.do) {
      case "open":
        current().onopen?.({});
        break;
      case "frame":
        done.raw = step.raw;
        current().onmessage?.({ data: step.raw });
        break;
      case "close":
        current().closed = true;
        current().onclose?.({});
        break;
      case "wait":
        done.ms = step.ms;
        await sleep(step.ms);
        break;
      case "syncFails":
        mode = "fail";
        release();
        for (let i = 0; i < 2000 && wallet.syncing; i++) await sleep(5);
        if (wallet.syncing) throw new Error(`${c.name}: the sync did not end`);
        mode = "hold";
        break;
      case "syncPasses": {
        const frames: string[] = [];
        atParameters = () => {
          const reached = { shielded: wallet.shielded.state.manifest.height, dust: wallet.dust.state.manifest.height, spendsHeld: wallet.dust.spendsHeld };
          done.reached = { heights: { shielded: reached.shielded, dust: reached.dust }, holdings: holdings(wallet) };
          for (const raw of step.frames(reached)) {
            frames.push(raw);
            current().onmessage?.({ data: raw });
          }
        };
        mode = "real";
        release();
        for (let i = 0; i < 24_000 && wallet.syncing; i++) await sleep(5);
        if (wallet.syncing) throw new Error(`${c.name}: the sync did not end`);
        const last = wallet.reports.at(-1);
        if (last?.error !== undefined) throw new Error(`${c.name}: the sync failed: ${last.error}`);
        if (done.reached === undefined) throw new Error(`${c.name}: the sync read no ledger parameters`);
        done.frames = frames;
        mode = "hold";
        break;
      }
      case "stop":
        wallet.stopFollowing();
        break;
      case "follow":
        done.everyHeights = step.everyHeights;
        wallet.follow(step.everyHeights, () => undefined);
        break;
    }
    await settle();
    done.after = record(wallet, syncs);
    steps.push(done);
  }
  wallet.stopFollowing();
  mode = "fail";
  release();
  for (let i = 0; i < 2000 && wallet.syncing; i++) await sleep(5);
  results.push({ name: c.name, everyHeights: c.everyHeights, setup: c.setup, steps });
}

const webCommit = execFileSync("git", ["-C", web, "rev-parse", "HEAD"], { encoding: "utf8" }).trim();
const fixture = {
  about:
    "The web wallet's Follow (src/wallet.ts) driven with made-up frames through a stand-in socket, step by step, and what it showed after each step. Written by scripts/follow-web-wallet.mts; replayed by Tests/UmbraWalletTests/FollowTests.swift.",
  webWallet: webCommit,
  phrase: "the BIP-39 test phrase of 32 zero bytes of entropy (public)",
  written: new Date().toISOString(),
  cases: results,
};
writeFileSync(out, `${JSON.stringify(fixture, null, 1)}\n`);
process.stdout.write(`${results.length} cases, ${results.reduce((n, r) => n + r.steps.length, 0)} steps written to ${out}\n`);
process.exit(0);
