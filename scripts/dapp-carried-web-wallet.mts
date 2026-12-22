// dApp transactions that carry Dust toward their fee (spec 00105, Decision 6), written as the fixture
// `Tests/UmbraWalletTests/Fixtures/dapp-carried.json` that `SentTransferTests` and the stand-in dApp
// (`scripts/stand-in-dapp.mjs`) read, with the web wallet's own draft of each fee.
//
//   cd <web wallet clone> && node --import tsx <this repository>/scripts/dapp-carried-web-wallet.mts <web wallet clone> \
//     <this repository>/Tests/UmbraWalletTests/Fixtures
//
// Each is the example counter's deploy (`dapp-counter.json`: proved, unbound, no fee) merged with an intent at segment 2
// whose Dust actions spend one chain of the transfer fixture's fee case "coins worth less than the fee taken first,
// completed by the next" (`transfer-web-wallet.json`: chain 0 worth about 0.5 DUST, chain 1 about 5.0 DUST at the
// declared time) for its whole value, dated at that case's Dust sync's block time, its time to live the deploy's own:
//
// - `part`: the deploy carries chain 0's value, less than its fee; the wallet's chains pay the rest.
// - `whole`: the deploy carries chain 1's value, more than its fee; no chain of the wallet's is taken.
//
// The spends' proofs are the ledger's mock proofs (of the real size, never verified): the wallet's check leaves the
// Dust proofs to the chain. The web wallet (with Decision 6) drafts each fee from the chains its transaction does not
// spend, as midnight-wallet nets the Dust a transaction carries: the fee, what the carried Dust pays of it, the passes and
// the chains' shares. The ledger's randomness is a fixed stream, so the bytes are the same at every run. Made-up keys
// only: nothing here is a real wallet's. The web wallet's clone is only read.

import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [WEB, OUT] = process.argv.slice(2);
if (WEB === undefined || OUT === undefined) throw new Error("usage: dapp-carried-web-wallet.mts <web wallet clone> <fixtures folder>");

// ---- The ledger's randomness as a fixed stream (as transfer-web-wallet.mts) ----

const sha256 = (...parts: Uint8Array[]): Uint8Array => {
  const h = createHash("sha256");
  for (const p of parts) h.update(p);
  return new Uint8Array(h.digest());
};
const label = (text: string): Uint8Array => sha256(new TextEncoder().encode(text));
let stream = { seed: new Uint8Array(32), counter: 0n, block: new Uint8Array(0), used: 0 };
const reseed = (seed: Uint8Array): void => {
  stream = { seed, counter: 0n, block: new Uint8Array(0), used: 0 };
};
Object.defineProperty(globalThis.crypto, "getRandomValues", {
  configurable: true,
  writable: true,
  value: <T extends ArrayBufferView | null>(buffer: T): T => {
    const bytes = new Uint8Array(buffer!.buffer, buffer!.byteOffset, buffer!.byteLength);
    for (let i = 0; i < bytes.length; i++) {
      if (stream.used === stream.block.length) {
        const counter = new Uint8Array(8);
        new DataView(counter.buffer).setBigUint64(0, stream.counter++, true);
        stream.block = sha256(stream.seed, counter);
        stream.used = 0;
      }
      bytes[i] = stream.block[stream.used++]!;
    }
    return buffer;
  },
});

// ---- The web wallet's code ----

const web = (path: string) => import(pathToFileURL(join(WEB, path)).href);
const { keysFromSecret } = await web("src/keys.ts");
const { nodePlatform } = await web("src/platform/node.ts");
const { feeChains, dustLocalState } = await web("src/send/dust.ts");
const { draftBalance, carriedDust, readProven } = await web("src/send/balance.ts");
const { toHex, fromHex, leToBigInt } = await web("src/lib/bytes.ts");
const platform = await nodePlatform();
const { ledger, kernel } = platform;
const webCommit = spawnSync("git", ["-C", WEB, "rev-parse", "--short", "HEAD"], { encoding: "utf8" }).stdout.trim();
const webChanged = spawnSync("git", ["-C", WEB, "diff", "--quiet", "HEAD"]).status !== 0;
const webLedger = JSON.parse(readFileSync(join(WEB, "node_modules/@midnightntwrk/ledger-v9/package.json"), "utf8")).version;

// ---- The fixtures read ----

const wallet = JSON.parse(readFileSync(join(OUT, "transfer-web-wallet.json"), "utf8"));
const counter = JSON.parse(readFileSync(join(OUT, "dapp-counter.json"), "utf8"));
const NETWORK: string = wallet.network;
if (counter.network !== NETWORK) throw new Error(`dapp-counter.json is of ${counter.network}, the transfer fixture of ${NETWORK}`);
const CASE = "coins worth less than the fee taken first, completed by the next";
const feeCase = wallet.feeCases.find((c: any) => c.name === CASE);
if (feeCase === undefined) throw new Error(`the transfer fixture has no fee case "${CASE}"`);
const keys = await keysFromSecret(ledger, kernel, wallet.secret);
const now = new Date(wallet.now * 1000);
const parameters = ledger.LedgerParameters.deserialize(fromHex(wallet.ledgerParameters));

// The fee case's Dust as the web wallet's sync holds it (the inverse of transfer-web-wallet.mts's `chainJson`).
const coinOf = (j: any) => ({
  initialValue: BigInt(j.initialValue), nonce: leToBigInt(fromHex(j.nonce, 32)), seq: j.seq, ctime: j.ctime * 1000, backingNight: j.backingNight, mtIndex: j.mtIndex,
});
const chainOf = (j: any) => ({
  index: j.index, record: fromHex(j.record), first: coinOf(j.first), last: coinOf(j.last), steps: j.steps, status: j.status,
  ...(j.commitmentPathHeight === null ? {} : { commitmentPathHeight: j.commitmentPathHeight }),
  ...(j.generationPathHeight === null ? {} : { generationPathHeight: j.generationPathHeight }),
  ...(j.commitmentPath === null ? {} : { commitmentPath: j.commitmentPath.map((s: string) => fromHex(s, 32)) }),
  ...(j.generationPath === null ? {} : { generationPath: j.generationPath.map((s: string) => fromHex(s, 32)) }),
});
const dust = { state: { manifest: feeCase.manifest, chains: feeCase.chains.map(chainOf) } };
const pool = feeChains(ledger, keys, dust);
const poolText = JSON.stringify(pool.map((f: any) => ({ index: f.chain.index, value: f.value.toString() })));
const fixturePool = JSON.stringify(feeCase.pool.map((f: any) => ({ index: f.index, value: f.value })));
if (poolText !== fixturePool) throw new Error(`the fee case's pool is ${poolText} here, ${fixturePool} in the fixture`);

const deploy = readProven(ledger, NETWORK, fromHex(counter.deploy));
const segments = [...deploy.intents!.keys()];
if (segments.length !== 1 || segments[0] !== 1) throw new Error(`the deploy's intents are at ${segments.join(", ")}, not at 1 alone`);
const ttl: Date = deploy.intents!.get(1)!.ttl;

/** A proof of a Dust spend's size, as the ledger's mock prover makes them, and a prover that answers each proof with it. */
function mockProver(unproven: any) {
  const proof = unproven.mockProve().intents.get(2).dustActions.spends[0].proof.serialize();
  return { check: async () => [], prove: async () => proof, lookupKey: async () => undefined };
}

/**
 * The deploy carrying chain `index`'s whole value at the declared time: merged with an intent at segment 2 that spends
 * it, mock-proved. The transaction, and what it carries (specks).
 */
async function carrying(index: number) {
  reseed(label(`umbra-ios-client dApp fixture: the deploy carrying chain ${index}`));
  const from = pool.find((f: any) => f.chain.index === index);
  if (from === undefined) throw new Error(`chain ${index} is not in the fee case's pool`);
  const local = dustLocalState(ledger, keys, dust, from.chain);
  const coin = local.utxos[0];
  const [, spend] = local.spend(keys.dust, coin, from.value, from.ctime);
  const intent = ledger.Intent.new(ttl);
  intent.dustActions = new ledger.DustActions("signature", "pre-proof", from.ctime, [spend], []);
  const part = ledger.Transaction.fromParts(NETWORK, undefined, undefined, intent);
  part.intents = new Map([[2, part.intents!.get(1)!]]);
  const proved = await part.prove(mockProver(part), ledger.CostModel.initialCostModel());
  const tx = deploy.merge(proved);
  const carried = carriedDust(tx, 0n);
  if (carried !== from.value) throw new Error(`the deploy carrying chain ${index} carries ${carried} specks, not its value ${from.value}`);
  return { tx, chain: index, carries: from.value as bigint };
}

/** The web wallet's draft of the fee of `tx`, from the fee case's chains that `tx` does not spend. */
function webDraft(made: Awaited<ReturnType<typeof carrying>>) {
  reseed(label(`umbra-ios-client dApp fixture: the web wallet's draft for chain ${made.chain}`));
  const chains = pool.filter((f: any) => f.chain.index !== made.chain);
  const draft = draftBalance(ledger, keys, {
    network: NETWORK,
    bytes: made.tx.serialize(),
    chains,
    localFor: (from: any) => dustLocalState(ledger, keys, dust, from.chain),
    parameters,
    graceSeconds: BigInt(feeCase.manifest.parameters.dustGracePeriodSeconds),
    ttl: new Date(now.getTime() + 30 * 60 * 1000),
    now,
  });
  return {
    fee: draft.fee.toString(),
    carried: draft.carried.toString(),
    passes: draft.passes,
    feeChains: draft.shares.map((s: any) => ({ chain: s.coin.chain.index, pays: s.pays.toString() })),
  };
}

const part = await carrying(0);
const whole = await carrying(1);
const entry = (made: Awaited<ReturnType<typeof carrying>>, about: string) => ({
  about,
  chain: made.chain,
  carries: made.carries.toString(),
  transaction: toHex(made.tx.serialize()),
  web: webDraft(made),
});
const fixture = {
  about:
    "The example counter's deploy (dapp-counter.json) carrying Dust toward its fee (spec 00105, Decision 6): merged with an intent at segment 2 whose Dust actions spend one chain of the transfer fixture's fee case (transfer-web-wallet.json) for its whole value, mock-proved, and the web wallet's draft of each fee from the case's chains the transaction does not spend. Written by scripts/dapp-carried-web-wallet.mts; made-up keys, nothing secret.",
  madeWith: `the web wallet (umbra-web-client ${webCommit}${webChanged ? " with changes not committed" : ""}) with @midnightntwrk/ledger-v9 ${webLedger}`,
  network: NETWORK,
  feeCase: CASE,
  now: wallet.now,
  part: entry(part, "carries chain 0's value, less than the fee: the wallet's chains pay the rest"),
  whole: entry(whole, "carries chain 1's value, more than the fee: no chain of the wallet's is taken"),
};
if (fixture.part.web.feeChains.length === 0 || fixture.whole.web.feeChains.length !== 0) {
  throw new Error(`the web wallet's drafts: part ${JSON.stringify(fixture.part.web)}, whole ${JSON.stringify(fixture.whole.web)}`);
}
writeFileSync(join(OUT, "dapp-carried.json"), `${JSON.stringify(fixture, null, 1)}\n`);
console.log(`wrote ${join(OUT, "dapp-carried.json")}: part ${JSON.stringify(fixture.part.web)}; whole ${JSON.stringify(fixture.whole.web)}`);
