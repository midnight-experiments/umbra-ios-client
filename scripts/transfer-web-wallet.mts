// The web wallet's own answers for a transfer from a synthetic chain of made-up keys, written as the fixture
// `Tests/UmbraWalletTests/Fixtures/transfer-web-wallet.json` (and the chain's ledger state, `transfer-state.bin`) that
// `TransferTests` replays: what the Swift side must take for each transfer and what its review must say.
//
//   cd <web wallet clone> && node --import tsx <this repository>/scripts/transfer-web-wallet.mts <web wallet clone> \
//     <this repository>/Tests/UmbraWalletTests/Fixtures
//
// 1. **The synthetic chain** and **what the wallet's last sync would hold** (its Zswap and Dust manifests, the group
//    record, the coins, the Dust chain with its first-coin record and two paths): steps 1 and 2 of the Rust library's
//    `mobile/tests/node/transfer-reference.mts` (universal-gpu-reinspire-client, commit 29725ad), copied with the
//    same labels and seeds, so the chain is the one the library's own vectors hold. The web wallet's package (its
//    `@midnightntwrk/ledger-v9`) builds it, as the ledger's integration tests build theirs.
// 2. **The coin choice**: the web wallet's own test cases of `chooseCoins` (`test/send.test.ts`) and more (equal values,
//    values past 2^64, refusals), each answered by `chooseCoins`.
// 3. **The pool of chains that can pay a fee**: made-up chains around the wallet's own (more and less valuable,
//    waiting, paying a transfer already sent, paths of another height or missing, a coin made after the block),
//    answered by `feeChains` (in ascending generation index, those worth 0 included).
// 4. **The transfers**: for each request, the steps of `draftTransfer` up to the unproved transaction with the
//    ledger's randomness as a fixed stream (SHA-256 blocks, as in the library's script), giving what the transfer took
//    (every chain that can pay) and its review (the chains that pay, each with its share, and the passes), or the
//    refusal's words; and `draftTransfer` itself, whose figures must be the steps'.
// 5. **The fee cases**: the shared table of the Dust coin choice (`fee-cases.json` in OUT, spec 00105, F1), each case
//    made again from Dust chains of the wallet's own, on a Dust ledger of their own, and drafted as in 4; the web
//    wallet's outcome must be the table's.
//
// Made-up keys only: nothing here is a real wallet's, so the fixture (and the transactions' lengths it records) is
// public. The web wallet's clone is only read.

import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [WEB, OUT] = process.argv.slice(2);
if (WEB === undefined || OUT === undefined) throw new Error("usage: transfer-web-wallet.mts <web wallet clone> <fixtures folder>");

// ---- The ledger's randomness as a fixed stream (as the library's script) ----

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
reseed(label("ps-client-mobile transfer reference: the synthetic chain"));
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
const { keysFromSecret, addressesOf } = await web("src/keys.ts");
const { nodePlatform } = await web("src/platform/node.ts");
const { chooseCoins, decodeShieldedAddress, shieldedTransfer, spendable, coinPath } = await web("src/send/shielded.ts");
const { feeChains, dustLocalState, payFeeWithDust, DustTooLow } = await web("src/send/dust.ts");
const { draftTransfer } = await web("src/send/transfer.ts");
const { generationInfo } = await web("src/sync/dust.ts");
const { GROUP_SIZE, NODE_BYTES, merklePath, generationValue, firstCoinRecord } = await web("src/lib/umbradb.ts");
const { groupRootOf } = await web("vendor/umbradb/src/private-sync/merkle/index.ts");
const { kernelTreeHash } = await web("src/sync/common.ts");
const { toHex, fromHex, bigIntToLe, leToBigInt } = await web("src/lib/bytes.ts");
const { entropyToMnemonic } = await web("node_modules/@scure/bip39/index.js");
const { wordlist } = await web("node_modules/@scure/bip39/wordlists/english.js");
const platform = await nodePlatform();
const { ledger, kernel } = platform;
const treeHash = kernelTreeHash(kernel);
const webCommit = spawnSync("git", ["-C", WEB, "rev-parse", "--short", "HEAD"], { encoding: "utf8" }).stdout.trim();
const webLedger = JSON.parse(readFileSync(join(WEB, "node_modules/@midnightntwrk/ledger-v9/package.json"), "utf8")).version;

// ---- 1. The synthetic chain (transfer-reference.mts, step 1) ----

const NETWORK = "local-test";
const HEIGHT = 1000;
const T0 = new Date("2026-12-01T00:00:00Z");
const later = (time: Date, s: number): Date => new Date(time.getTime() + s * 1000);
const seconds = (date: Date | number): number => Math.floor((typeof date === "number" ? date : date.getTime()) / 1000);
const blockContext = (time: Date) => ({ secondsSinceEpoch: BigInt(seconds(time)), secondsSinceEpochErr: 0, parentBlockHash: "00".repeat(32), lastBlockTime: BigInt(seconds(time) - 6) });
const pattern = (length: number, f: (i: number) => number): Uint8Array => Uint8Array.from({ length }, (_, i) => f(i) & 0xff);

const mnemonic: string = entropyToMnemonic(pattern(32, (i) => 7 * i + 3), wordlist);
const keys = await keysFromSecret(ledger, kernel, mnemonic);
const recipientKeys = await keysFromSecret(ledger, kernel, entropyToMnemonic(pattern(32, (i) => 11 * i + 5), wordlist));
const recipient: string = addressesOf(recipientKeys, NETWORK).shielded;
const TOKEN_A: string = ledger.shieldedToken().raw;
const TOKEN_B: string = toHex(label("ps-client-mobile transfer reference: token B"));

let state = ledger.LedgerState.blank(NETWORK);
const events: unknown[] = [];
const setup = new ledger.WellFormedStrictness();
setup.enforceBalancing = false;
setup.verifySignatures = false;
const applyAt = (tx: any, strictness: any, time: Date): void => {
  const verified = tx.wellFormed(state, strictness, time);
  const [next, result] = state.apply(verified, new ledger.TransactionContext(state, blockContext(time)));
  if (result.type !== "success") throw new Error(`a setup transaction did not apply: ${result.type}`);
  state = next;
  events.push(...result.events);
};
const dustKeys = [ledger.DustSecretKey.fromSeed(label("dust filler 0")).publicKey, keys.dustPublicKey, ledger.DustSecretKey.fromSeed(label("dust filler 1")).publicKey];
const nightKeys = [0, 1, 2].map((i) => ledger.signatureVerifyingKey(ledger.signingKeyFromBip340(label(`night ${i}`))));
const nightValues = [1_000_000n, 10_000_000n, 2_000_000n];
let time = T0;
for (let i = 0; i < 3; i++) {
  const intent = ledger.Intent.new(later(time, 600));
  intent.dustActions = new ledger.DustActions("signature", "pre-proof", time, [], [new ledger.DustRegistration("signature", nightKeys[i], dustKeys[i], 0n)]);
  applyAt(ledger.Transaction.fromParts(NETWORK, undefined, undefined, intent), setup, time);
}
time = later(time, 10);
state = state.postBlockUpdate(time);
for (let i = 0; i < 3; i++) {
  state = state.testingDistributeNight(ledger.addressFromKey(nightKeys[i]), nightValues[i], time);
  const claim = new ledger.ClaimRewardsTransaction("signature-erased", NETWORK, nightValues[i], nightKeys[i], toHex(label(`claim ${i}`)), new ledger.SignatureErased());
  applyAt(ledger.Transaction.fromRewards(claim), new ledger.WellFormedStrictness(), time);
}
time = later(time, 86_400);
state = state.postBlockUpdate(time);
const fillers = [0, 1, 2].map((i) => ledger.ZswapSecretKeys.fromSeed(label(`zswap filler ${i}`)));
const gifts: [string | number, string, bigint][] = [
  [0, TOKEN_A, 777n],
  ["wallet", TOKEN_A, 300_000n],
  [1, TOKEN_B, 5n],
  ["wallet", TOKEN_A, 1_200_000n],
  ["wallet", TOKEN_B, 50_000n],
  [2, TOKEN_A, 42n],
  ["wallet", TOKEN_A, 500_000n],
];
for (const [to, type, value] of gifts) {
  const owner = to === "wallet" ? { cpk: keys.coinPublicKey, epk: keys.encryptionPublicKey } : { cpk: fillers[to as number].coinPublicKey, epk: fillers[to as number].encryptionPublicKey };
  const out = ledger.ZswapOutput.new(ledger.createShieldedCoinInfo(type, value), 0, owner.cpk, owner.epk);
  applyAt(ledger.Transaction.fromParts(NETWORK, ledger.ZswapOffer.fromOutput(out, type, value)), setup, time);
}
const blockTime = later(time, 10);
state = state.postBlockUpdate(blockTime);
const now = later(blockTime, 60);
const tblock = later(now, 6);

// ---- What the wallet's last sync would hold (transfer-reference.mts, step 2) ----

function tree(leaves: Uint8Array[]) {
  if (leaves.length === 0 || leaves.length >= GROUP_SIZE) throw new Error("the synthetic trees hold 1 to 255 leaves");
  const record = new Uint8Array(GROUP_SIZE * NODE_BYTES);
  leaves.forEach((leaf, i) => record.set(leaf, i * NODE_BYTES));
  const roots = { size: leaves.length, closedRoots: new Uint8Array(0), openRoot: groupRootOf(treeHash, record, leaves.length) };
  const pathOf = (position: number) => merklePath(treeHash, roots, position, record);
  return { record, roots, root: pathOf(0).root as Uint8Array, pathOf };
}
const details = events.map((e: any) => e.content);
const eventBytes = events.map((e: any) => e.serialize());
const freshEvents = () => eventBytes.map((b: Uint8Array) => ledger.Event.deserialize(b));
const zswapLeaves: Uint8Array[] = [];
for (const e of details.filter((d: any) => d.tag === "zswapOutput")) zswapLeaves[Number(e.mtIndex)] = fromHex(e.commitment, 32);
const zswapTree = tree(zswapLeaves);
const zswapLocal = new ledger.ZswapLocalState().replayEvents(keys.zswap, freshEvents());
if (zswapLocal.merkleTreeRoot !== leToBigInt(zswapTree.root)) throw new Error("the Zswap tree from the events does not give the chain's root");
const initial = details.filter((d: any) => d.tag === "dustInitialUtxo");
const firstCoin = (d: any, mtIndex: number) => ({ initialValue: 0n, owner: d.generation.owner, nonce: ledger.dustFirstNonce(d.generation.nonce, d.generation.owner), seq: 0, ctime: d.blockTime, backingNight: d.generation.nonce, mtIndex: BigInt(mtIndex) });
const commitmentTree = tree(initial.map((d: any, i: number) => bigIntToLe(ledger.dustCommitment(firstCoin(d, i)), 32)));
const generationTree = tree(initial.map((d: any) => generationValue(ledger, { value: d.generation.value, owner: d.generation.owner, nonce: fromHex(d.generation.nonce, 32), dtime: undefined })));
const dustLocal = new ledger.DustLocalState(state.parameters.dust).replayEvents(keys.dust, freshEvents());
if (dustLocal.commitmentTreeRoot() !== leToBigInt(commitmentTree.root)) throw new Error("the Dust commitment tree from the events does not give the chain's root");
if (dustLocal.generatingTreeRoot() !== leToBigInt(generationTree.root)) throw new Error("the generation tree from the events does not give the chain's root");
const [ownUtxo] = dustLocal.utxos;
const chainIndex = initial.findIndex((d: any) => d.generation.owner === keys.dustPublicKey);
if (ownUtxo === undefined || chainIndex !== 1 || Number(ownUtxo.mtIndex) !== 1) throw new Error("the wallet's Dust coin is not the second");

const dustParameters = state.parameters.dust;
const parameters = { nightDustRatio: String(dustParameters.nightDustRatio), generationDecayRate: String(dustParameters.generationDecayRate), dustGracePeriodSeconds: String(dustParameters.dustGracePeriodSeconds) };
const GENESIS = "00".repeat(32);
const blockTimeText = blockTime.toISOString().replace(/\.\d{3}Z$/, "Z");
const shieldedManifest = {
  module: "mod-shielded",
  genesis: GENESIS,
  height: HEIGHT,
  blockTime: blockTimeText,
  names: { commitments: { entries: zswapLeaves.length }, paths: { root: toHex(zswapTree.root), openRoot: toHex(zswapTree.roots.openRoot) } },
};
const dustManifest = {
  module: "mod-dust",
  genesis: GENESIS,
  height: HEIGHT,
  blockTime: blockTimeText,
  eraFirstHeight: 0,
  parameters,
  names: { paths: { root: toHex(commitmentTree.root) }, "generation-paths": { root: toHex(generationTree.root) } },
};
const ownCoins = [...zswapLocal.coins].map((c: any) => {
  const info = { type: c.type, nonce: c.nonce, value: c.value };
  return {
    position: Number(c.mt_index),
    commitment: ledger.coinCommitment(info, keys.coinPublicKey),
    nonce: c.nonce,
    type: c.type,
    value: c.value,
    nullifier: ledger.coinNullifier(info, keys.zswap.coinSecretKey),
    foundAt: HEIGHT,
    spentEntries: [],
    pathHeight: HEIGHT,
  };
}).sort((a: any, b: any) => a.position - b.position);
const shieldedWallet = {
  state: { manifest: shieldedManifest, coins: ownCoins },
  groups: new Map([[0, { record: zswapTree.record, full: false, height: HEIGHT }]]),
  roots: zswapTree.roots.closedRoots,
  memo: undefined,
  tree: undefined,
};
const own = initial[chainIndex];
const lastCoin = { initialValue: 0n, nonce: ownUtxo.nonce, seq: 0, ctime: ownUtxo.ctime.getTime(), backingNight: ownUtxo.backingNight, mtIndex: Number(ownUtxo.mtIndex) };
const ownChain = {
  index: chainIndex,
  record: firstCoinRecord({ initialNonce: fromHex(own.generation.nonce, 32), initialValue: 0n, creationTime: BigInt(seconds(own.blockTime)), position: BigInt(lastCoin.mtIndex), nightValue: own.generation.value, spentTime: null }),
  first: lastCoin,
  last: lastCoin,
  steps: 0,
  status: "checked",
  commitmentPathHeight: HEIGHT,
  generationPathHeight: HEIGHT,
  commitmentPath: commitmentTree.pathOf(lastCoin.mtIndex).siblings,
  generationPath: generationTree.pathOf(chainIndex).siblings,
};
const dustWallet = { state: { manifest: dustManifest, chains: [ownChain] } };
const ledgerParameters = toHex(state.parameters.serialize());

const le32 = (x: bigint): string => toHex(bigIntToLe(x, 32));
const coinJson = (c: any) => ({ initialValue: c.initialValue.toString(), nonce: le32(c.nonce), seq: c.seq, ctime: seconds(c.ctime), backingNight: c.backingNight, mtIndex: c.mtIndex });
const chainJson = (c: any) => ({
  index: c.index, record: toHex(c.record), first: coinJson(c.first), last: coinJson(c.last), steps: c.steps, status: c.status,
  commitmentPathHeight: c.commitmentPathHeight ?? null, generationPathHeight: c.generationPathHeight ?? null,
  commitmentPath: c.commitmentPath === undefined ? null : c.commitmentPath.map((s: Uint8Array) => toHex(s)),
  generationPath: c.generationPath === undefined ? null : c.generationPath.map((s: Uint8Array) => toHex(s)),
  sentIn: c.sentIn ?? null,
});
const sync = {
  shielded: {
    manifest: shieldedManifest,
    groups: [{ group: 0, record: toHex(zswapTree.record), full: false, height: HEIGHT }],
    roots: toHex(zswapTree.roots.closedRoots),
    coins: ownCoins.map((c: any) => ({ ...c, value: c.value.toString() })),
  },
  dust: { manifest: dustManifest, chains: [chainJson(ownChain)] },
  parameters: { parameters: `0x${ledgerParameters}` },
};

// ---- 2. The coin choice ----

const choices = [];
const valued = (list: [number, bigint][]) => list.map(([position, value]) => ({ position, value, commitment: "", nonce: "", type: "t", nullifier: "", foundAt: 0, spentEntries: [] }));
const choiceSets: [string, [number, bigint][], bigint[]][] = [
  ["the web wallet's test (test/send.test.ts)", [[1, 5n], [2, 50n], [3, 20n], [4, 7n]], [6n, 50n, 60n, 82n, 83n, 0n]],
  ["equal values, taken by position", [[9, 10n], [3, 10n], [7, 10n], [5, 4n]], [4n, 5n, 10n, 11n, 21n, 24n, 25n]],
  ["one coin", [[12, 1n]], [1n, 2n]],
  ["values past 2^64", [[0, 18_446_744_073_709_551_616n], [1, 36_893_488_147_419_103_232n], [2, 1n]], [18_446_744_073_709_551_615n, 18_446_744_073_709_551_617n, 55_340_232_221_128_654_849n, 55_340_232_221_128_654_850n]],
  ["no coin", [], [1n]],
];
for (const [name, list, amounts] of choiceSets) {
  for (const amount of amounts) {
    let chosen: number[] | null = null;
    let error: string | null = null;
    try {
      chosen = chooseCoins(valued(list), amount).map((c: any) => c.position);
    } catch (e) {
      error = (e as Error).message;
    }
    choices.push({ name, coins: list.map(([position, value]) => ({ position, value: value.toString() })), amount: amount.toString(), chosen, error });
  }
}

// ---- 3. The fee-coin choice ----

const owner: bigint = keys.dustPublicKey;
const made = (index: number, nightValue: bigint, createdAt: Date, extra: Record<string, unknown>) => {
  const nonce = label(`ps-client-mobile fee chain ${index}`);
  nonce[31] = 0;
  const coin = { initialValue: 0n, nonce: ledger.dustFirstNonce(toHex(nonce), owner), seq: 0, ctime: createdAt.getTime(), backingNight: toHex(nonce), mtIndex: 10 + index };
  return {
    index,
    record: firstCoinRecord({ initialNonce: nonce, initialValue: 0n, creationTime: BigInt(seconds(createdAt)), position: BigInt(coin.mtIndex), nightValue, spentTime: null }),
    first: coin,
    last: coin,
    steps: 0,
    status: "checked",
    commitmentPathHeight: HEIGHT,
    generationPathHeight: HEIGHT,
    commitmentPath: ownChain.commitmentPath,
    generationPath: ownChain.generationPath,
    ...extra,
  };
};
const early = later(T0, 600);
const feeSets = [
  { name: "the wallet's own chain alone", chains: [ownChain] },
  {
    name: "chains around the wallet's own",
    chains: [
      made(20, 50_000_000n, early, {}),
      ownChain,
      made(21, 3_000_000n, early, { status: "waiting" }),
      made(22, 80_000_000n, early, { sentIn: "ab".repeat(32) }),
      made(23, 70_000_000n, early, { commitmentPathHeight: HEIGHT - 1 }),
      made(24, 60_000_000n, early, { generationPath: undefined }),
      made(25, 90_000_000n, later(blockTime, 1), {}),
      made(26, 1_000n, early, {}),
      made(27, 40_000_000n, early, { status: "not-checkable" }),
      made(28, 50_000_000n, early, {}),
    ],
  },
  { name: "no chain can pay", chains: [made(30, 5_000_000n, early, { status: "waiting" })] },
];
const poolJson = (f: any) => ({ index: f.chain.index, value: f.value.toString(), ctime: seconds(f.ctime), height: f.height });
const fees = feeSets.map((set) => ({
  name: set.name,
  chains: set.chains.map(chainJson),
  pool: feeChains(ledger, keys, { state: { manifest: dustManifest, chains: set.chains } }).map(poolJson),
}));

// ---- 3b. A Dust world for the fee cases ----

/**
 * A ledger of the wallet's own Dust chains alone, synced at the synthetic chain's height and block time: chain i from
 * `nights[i]` STAR of NIGHT registered at `T0` and given 10 s later, worth about 0.714 DUST a NIGHT at the block time;
 * one whose NIGHT is `spent` (seconds after it was given) decays from then, to 0 when spent early enough. What the
 * wallet's last Dust sync would hold of it: the manifest (its roots) and every chain with its first-coin record and its two paths.
 */
function dustWorld(nights: readonly { night: bigint; spent?: number }[]) {
  let world = ledger.LedgerState.blank(NETWORK);
  const bytes: Uint8Array[] = [];
  const applyIn = (tx: any, strictness: any, at: Date): void => {
    const verified = tx.wellFormed(world, strictness, at);
    const [next, result] = world.apply(verified, new ledger.TransactionContext(world, blockContext(at)));
    if (result.type !== "success") throw new Error(`a fee case's setup transaction did not apply: ${result.type}`);
    world = next;
    bytes.push(...result.events.map((e: any) => e.serialize()));
  };
  const signing = nights.map((_, i) => ledger.signingKeyFromBip340(label(`fee case night ${i}`)));
  const verifying = signing.map((k: any) => ledger.signatureVerifyingKey(k));
  for (const key of verifying) {
    const intent = ledger.Intent.new(later(T0, 600));
    intent.dustActions = new ledger.DustActions("signature", "pre-proof", T0, [], [new ledger.DustRegistration("signature", key, keys.dustPublicKey, 0n)]);
    applyIn(ledger.Transaction.fromParts(NETWORK, undefined, undefined, intent), setup, T0);
  }
  const give = (i: number, at: Date): void => {
    world = world.testingDistributeNight(ledger.addressFromKey(verifying[i]), nights[i]!.night, at);
    const claim = new ledger.ClaimRewardsTransaction("signature-erased", NETWORK, nights[i]!.night, verifying[i], toHex(label(`fee case claim ${i}`)), new ledger.SignatureErased());
    applyIn(ledger.Transaction.fromRewards(claim), new ledger.WellFormedStrictness(), at);
  };
  const spend = (i: number, at: Date): void => {
    const utxo = [...world.utxo.filter(ledger.addressFromKey(verifying[i]))].find((u: any) => u.value === nights[i]!.night);
    if (utxo === undefined) throw new Error(`fee case chain ${i} holds no Night coin to spend`);
    const intent = ledger.Intent.new(later(at, 600));
    const away = ledger.addressFromKey(ledger.signatureVerifyingKey(ledger.signingKeyFromBip340(label(`fee case away ${i}`))));
    const offer = ledger.UnshieldedOffer.new([{ ...utxo, owner: verifying[i] }], [{ value: nights[i]!.night, owner: away, type: utxo.type }], []);
    intent.guaranteedUnshieldedOffer = offer;
    intent.guaranteedUnshieldedOffer = offer.addSignatures([new ledger.SignatureEnabled(ledger.signData(signing[i], intent.signatureData(1)))]);
    const loose = new ledger.WellFormedStrictness();
    loose.enforceBalancing = false;
    applyIn(ledger.Transaction.fromParts(NETWORK, undefined, undefined, intent), loose, at);
  };
  const given = later(T0, 10);
  world = world.postBlockUpdate(given);
  nights.forEach((_, i) => give(i, given));
  const spends = [...nights.entries()].filter(([, n]) => n.spent !== undefined);
  for (const at of [...new Set(spends.map(([, n]) => n.spent!))].sort((a, b) => a - b)) {
    world = world.postBlockUpdate(later(given, at));
    for (const [i] of spends.filter(([, n]) => n.spent === at)) spend(i, later(given, at));
  }
  world = world.postBlockUpdate(blockTime);

  const fresh = () => bytes.map((b) => ledger.Event.deserialize(b));
  const made = fresh().map((e: any) => e.content).filter((d: any) => d.tag === "dustInitialUtxo");
  if (made.length !== nights.length || made.some((d: any) => d.generation.owner !== keys.dustPublicKey)) throw new Error("the fee cases' world holds other Dust chains than the wallet's");
  const local = new ledger.DustLocalState(world.parameters.dust).replayEvents(keys.dust, fresh());
  const utxos = made.map((d: any) => local.utxos.find((u: any) => u.backingNight === d.generation.nonce));
  const infos = utxos.map((u: any) => local.generationInfo(u));
  const commitments = tree(made.map((d: any, i: number) => bigIntToLe(ledger.dustCommitment(firstCoin(d, i)), 32)));
  const generations = tree(infos.map((g: any) => generationValue(ledger, { value: g.value, owner: g.owner, nonce: fromHex(g.nonce, 32), dtime: g.dtime === undefined ? undefined : BigInt(seconds(g.dtime)) })));
  if (local.commitmentTreeRoot() !== leToBigInt(commitments.root)) throw new Error("the fee cases' Dust commitment tree does not give the chain's root");
  if (local.generatingTreeRoot() !== leToBigInt(generations.root)) throw new Error("the fee cases' generation tree does not give the chain's root");
  const manifest = { ...dustManifest, names: { paths: { root: toHex(commitments.root) }, "generation-paths": { root: toHex(generations.root) } } };
  const chains = made.map((d: any, i: number) => {
    const u = utxos[i];
    const coin = { initialValue: 0n, nonce: u.nonce, seq: 0, ctime: u.ctime.getTime(), backingNight: u.backingNight, mtIndex: Number(u.mtIndex) };
    if (coin.mtIndex !== i) throw new Error(`fee case chain ${i}'s coin is not at its index`);
    return {
      index: i,
      record: firstCoinRecord({ initialNonce: fromHex(d.generation.nonce, 32), initialValue: 0n, creationTime: BigInt(seconds(d.blockTime)), position: BigInt(i), nightValue: d.generation.value, spentTime: infos[i].dtime === undefined ? null : BigInt(seconds(infos[i].dtime)) }),
      first: coin,
      last: coin,
      steps: 0,
      status: "checked",
      commitmentPathHeight: HEIGHT,
      generationPathHeight: HEIGHT,
      commitmentPath: commitments.pathOf(i).siblings,
      generationPath: generations.pathOf(i).siblings,
    };
  });
  return { manifest, chains };
}

// ---- 4. The transfers ----

const INTENT_TTL_MS = 30 * 60 * 1000;
const realNow = Date.now;
/** The pool's chains as `draftTransfer` takes each: its coin, Night record, both paths and the roots of `manifest`. */
function dustJson(f: any, manifest: any) {
  const chain = f.chain;
  const info = generationInfo(owner, chain.record);
  return {
    coin: { initialValue: chain.last.initialValue.toString(), owner: le32(owner), nonce: le32(chain.last.nonce), seq: chain.last.seq, ctime: seconds(chain.last.ctime), backingNight: chain.last.backingNight, mtIndex: chain.last.mtIndex },
    generationInfo: { value: info.value.toString(), owner: le32(info.owner), nonce: info.nonce, dtime: info.dtime === undefined ? null : seconds(info.dtime) },
    generationIndex: chain.index,
    commitmentSiblings: chain.commitmentPath.map((s: Uint8Array) => toHex(s)),
    generationSiblings: chain.generationPath.map((s: Uint8Array) => toHex(s)),
    commitmentRoot: manifest.names.paths.root,
    generationRoot: manifest.names["generation-paths"].root,
    height: f.height,
    blockTime: seconds(f.ctime),
    parameters: { nightDustRatio: parameters.nightDustRatio, generationDecayRate: Number(parameters.generationDecayRate), dustGracePeriodSeconds: parameters.dustGracePeriodSeconds },
  };
}

/** `draftTransfer`'s steps up to the unproved transaction, from `dust` (the wallet's last Dust sync). */
function steps(request: { type: string; amount: bigint; to: string }, dust: any = dustWallet) {
  const to = decodeShieldedAddress(request.to, NETWORK);
  const coins = chooseCoins(spendable(shieldedWallet, request.type), request.amount);
  const paths = coins.map((c: any) => coinPath(kernel, shieldedWallet, c));
  const transfer = shieldedTransfer(ledger, kernel, keys, shieldedWallet, { coins, recipient: to, amount: request.amount });
  const base = ledger.Transaction.fromParts(NETWORK, transfer.offer);
  // The pool: every chain that can pay now, those worth 0 included; `payFeeWithDust` chooses among them.
  const chains = feeChains(ledger, keys, dust);
  const first = chains[0];
  if (first === undefined) throw new Error("no Dust coin of this wallet can pay a fee now: it holds none, or each pays a transfer already sent");
  const grace = Number(dust.state.manifest.parameters.dustGracePeriodSeconds) * 1000;
  const goodUntil = first.ctime.getTime() + grace;
  if (Date.now() > goodUntil - 60_000) throw new Error(`the Dust paths are of ${first.ctime.toISOString()}, too old for the chain to take a spend dated then: sync again`);
  const localFor = (from: any) => dustLocalState(ledger, keys, dust, from.chain);
  const parsed = ledger.LedgerParameters.deserialize(fromHex(ledgerParameters));
  const ttl = new Date(Date.now() + INTENT_TTL_MS);
  const paid = payFeeWithDust(ledger, keys, { network: NETWORK, base, chains, localFor, ttl, parameters: parsed });
  return {
    inputs: {
      request: { type: request.type, amount: request.amount.toString(), to: request.to },
      coins: coins.map((c: any) => ({ position: c.position, value: c.value.toString(), commitment: c.commitment, nullifier: c.nullifier })),
      paths: paths.map((path: any, i: number) => ({ position: coins[i].position, siblings: path.siblings.map((s: Uint8Array) => toHex(s)), root: toHex(path.root) })),
      root: transfer.root,
      rootHeight: transfer.rootHeight,
      feeChains: chains.map(poolJson),
      dust: chains.map((f: any) => dustJson(f, dust.state.manifest)),
      goodUntil: seconds(goodUntil),
      now: seconds(now),
    },
    review: {
      tokenType: transfer.type,
      amount: request.amount.toString(),
      to: request.to.trim(),
      inputs: transfer.inputs.map((i: any) => ({ position: i.position, value: i.value.toString(), nullifier: i.nullifier })),
      paymentCommitment: transfer.payment.commitment,
      change: transfer.change === null ? null : transfer.change.value.toString(),
      changeCommitment: transfer.change === null ? null : transfer.change.commitment,
      rootHeight: transfer.rootHeight,
      root: transfer.root,
      fee: paid.fee.toString(),
      feeRounds: paid.passes,
      feeChains: paid.shares.map((share: any) => ({ chain: share.coin.chain.index, pays: share.pays.toString() })),
      dustHeight: first.height,
      dustTime: seconds(first.ctime),
      goodUntil: seconds(goodUntil),
      ttl: seconds(ttl),
    },
    order: paid.order,
    transactionBytes: paid.transaction.serialize().length,
  };
}

/** The steps, then `draftTransfer` itself from the same stream, whose figures must be the steps'. */
async function drafted(request: { type: string; amount: bigint; to: string }, seed: Uint8Array, dust: any = dustWallet) {
  reseed(seed);
  Date.now = () => now.getTime();
  try {
    const result = steps(request, dust);
    reseed(seed);
    const draft = await draftTransfer({ ...platform, now: () => 0 }, keys, shieldedWallet, dust, { network: NETWORK, prover: "http://127.0.0.1:1" }, request, ledgerParameters);
    const f = draft.review;
    const r = result.review;
    const agrees = f.fee === r.fee && f.change === r.change && f.rootHeight === r.rootHeight && JSON.stringify(f.feeChains) === JSON.stringify(r.feeChains) &&
      f.dustHeight === r.dustHeight && f.dustTime === new Date(r.dustTime * 1000).toISOString() && f.goodUntil === new Date(r.goodUntil * 1000).toISOString() &&
      JSON.stringify(f.inputs) === JSON.stringify(r.inputs.map((x: any) => ({ position: x.position, value: x.value })));
    if (!agrees) throw new Error(`draftTransfer's figures are not the steps' for ${request.amount} of ${request.type}`);
    return result;
  } finally {
    Date.now = realNow;
  }
}

const otherNetwork: string = addressesOf(recipientKeys, "preprod").shielded;
const requests = [
  { name: "two coins and change", type: TOKEN_A, amount: 1_500_000n, to: recipient },
  { name: "one coin and change", type: TOKEN_A, amount: 400_000n, to: recipient },
  { name: "one coin, no change", type: TOKEN_A, amount: 300_000n, to: recipient },
  { name: "every coin of token A, no change", type: TOKEN_A, amount: 2_000_000n, to: recipient },
  { name: "token B, one coin, no change", type: TOKEN_B, amount: 50_000n, to: recipient },
  { name: "token B, one coin and change", type: TOKEN_B, amount: 1n, to: recipient },
  { name: "more than the coins hold", type: TOKEN_A, amount: 2_000_001n, to: recipient },
  { name: "nothing", type: TOKEN_A, amount: 0n, to: recipient },
  { name: "an address of another network", type: TOKEN_A, amount: 1n, to: otherNetwork },
];
const transfers = [];
for (const [i, request] of requests.entries()) {
  const seed = label(`umbra-ios-client transfer fixture: case ${i}`);
  try {
    transfers.push({ name: request.name, seed: toHex(seed), ...(await drafted(request, seed)), error: null });
  } catch (error) {
    const message = (error as Error).message;
    if (message.startsWith("draftTransfer's figures")) throw new Error(`case ${i}: ${message}`);
    transfers.push({ name: request.name, seed: toHex(seed), inputs: { request: { type: request.type, amount: request.amount.toString(), to: request.to } }, error: message });
  }
}

// ---- 5. The fee cases ----

// The shared table of the Dust coin choice (spec 00105, F1: `fee-cases.json`, midnight-wallet's choice on abstract
// coins and prices), each case made again from the wallet's own chains, priced by the ledger: a transfer of 400,000 of
// token A (one coin and change) costs about 1.2375 DUST without Dust, and each Dust spend about 0.31 DUST more (0.056 for
// the intent). The chains' values (STAR of NIGHT, about 0.714 DUST a NIGHT at the block time) are picked so that the
// web wallet's choice gives each case's outcome: the order, the passes, the coins taken in order, or the refusal's
// reason. The case of the cost of each spend leaving two coins short is not made: it needs a spend's cost near the
// fee without Dust (100 against 200), where a shielded transfer's is a quarter of it. Two cases take more coins than the
// table's (a fifth coin of 0.26 DUST, `d2`), as four coins of the table's kind do not run out at this price.
const table = JSON.parse(readFileSync(join(OUT, "fee-cases.json"), "utf8"));
const FEE_REQUEST = { type: TOKEN_A, amount: 400_000n, to: recipient };
type Coin = readonly [id: string, index: number, star: bigint, spent?: number];
const smallFive: Coin[] = [["a", 1, 364_000n], ["b", 2, 364_000n], ["c", 3, 364_000n], ["d", 4, 364_000n], ["d2", 4.5, 364_000n], ["e", 5, 2_450_000n]];
const realized: { table: string; coins: Coin[] }[] = [
  { table: "one coin holds the fee: the smallest worth more than 0 pays", coins: [["c7", 7, 21_000_000n], ["c3", 3, 4_200_000n], ["c9", 9, 8_400_000n]] },
  { table: "coins worth less than the fee taken first, completed by the next", coins: [["a", 1, 700_000n], ["b", 2, 7_000_000n]] },
  { table: "a second pass when the price grows past the first pass's coins", coins: [["a", 1, 1_960_000n], ["b", 2, 7_000_000n]] },
  { table: "two passes over four coins take three", coins: [["a", 1, 840_000n], ["b", 2, 1_120_000n], ["c", 3, 5_600_000n], ["d", 4, 14_000_000n]] },
  { table: "smallest first runs out: the retry takes the largest first", coins: smallFive },
  { table: "a coin worth 0 left in the pool: smallest first declines, no retry", coins: [...smallFive, ["z", 6, 1_000_000n, 10]] },
  { table: "coins worth 0 are never taken", coins: [["z", 1, 1_000_000n, 10], ["a", 2, 7_000_000n]] },
  { table: "not enough in either order", coins: [["a", 1, 980_000n], ["b", 2, 980_000n]] },
  { table: "no coin at all", coins: [] },
  { table: "equal values keep the pool's order (ascending generation index)", coins: [["p", 7, 4_200_000n], ["q", 3, 4_200_000n]] },
  { table: "the use case: chain 1051 (NIGHT spent, 3,857.2 DUST) is smaller than chain 1052 (25,005 DUST) and pays", coins: [["1052", 1052, 30_000_000n], ["1051", 1051, 20_000_000n, 50_000]] },
];
const feeCases = [];
for (const [i, c] of realized.entries()) {
  const expected = table.cases.find((t: any) => t.name === c.table)?.expected;
  if (expected === undefined) throw new Error(`no case of the table is named "${c.table}"`);
  // The world holds the chains in the order of the table's indexes; the sync lists them as the table lists its coins.
  const byIndex = [...c.coins].sort((a, b) => a[1] - b[1]);
  const world = c.coins.length === 0 ? { manifest: dustManifest, chains: [] } : dustWorld(byIndex.map(([, , star, spent]) => ({ night: star, ...(spent === undefined ? {} : { spent }) })));
  const ids = Object.fromEntries(byIndex.map(([id], index) => [id, index]));
  const chains = c.coins.map(([id]) => world.chains[ids[id]!]!);
  const dust = { state: { manifest: world.manifest, chains } };
  const seed = label(`umbra-ios-client transfer fixture: fee case ${i}`);
  const what = `fee case ${i} (${c.table})`;
  let result: any;
  try {
    result = { ...(await drafted(FEE_REQUEST, seed, dust)), error: null, reason: null };
  } catch (error) {
    if ((error as Error).message.startsWith("draftTransfer's figures")) throw new Error(`${what}: ${(error as Error).message}`);
    result = { inputs: { request: { type: FEE_REQUEST.type, amount: FEE_REQUEST.amount.toString(), to: FEE_REQUEST.to } }, error: (error as Error).message, reason: error instanceof DustTooLow ? error.reason : null };
  }
  // The table's outcome: the coins it takes, by the ids it names, in the order taken, or its refusal.
  const name = Object.fromEntries(Object.entries(ids).map(([id, index]) => [index, id]));
  if (expected.ok) {
    if (result.error !== null) throw new Error(`${what}: the web wallet refused (${result.error}), the table pays`);
    const got = { order: result.order, passes: result.review.feeRounds, taken: result.review.feeChains.map((s: any) => name[s.chain]) };
    const want = { order: expected.order, passes: expected.passes, taken: expected.taken.map((t: any) => t.id) };
    if (JSON.stringify(got) !== JSON.stringify(want)) throw new Error(`${what}: the web wallet gives ${JSON.stringify(got)}, the table ${JSON.stringify(want)}`);
  } else if (result.error === null || (result.reason ?? (c.coins.length === 0 ? "exhausted" : null)) !== expected.reason) {
    throw new Error(`${what}: the web wallet gives ${result.error ?? "a draft"} (${result.reason}), the table refuses (${expected.reason})`);
  }
  feeCases.push({
    name: c.table,
    ids,
    manifest: world.manifest,
    chains: chains.map(chainJson),
    pool: feeChains(ledger, keys, dust).map(poolJson),
    seed: toHex(seed),
    ...result,
  });
}

const changed = spawnSync("git", ["-C", WEB, "diff", "--quiet", "HEAD"]).status !== 0;
const fixture = {
  about: "A synthetic chain from made-up keys (a mnemonic from fixed entropy, other keys from fixed seeds), what the wallet's last sync would hold of it, and the web wallet's own answers: the coin choice, the pools of Dust chains that can pay a fee, each transfer's inputs and review (the ledger's randomness a fixed stream) or its refusal, and the fee cases: the shared table's cases (fee-cases.json) made from the wallet's own Dust chains, each with the web wallet's draft. Written by scripts/transfer-web-wallet.mts.",
  madeWith: `the web wallet (umbra-web-client ${webCommit}${changed ? " with changes not committed" : ""}) with @midnightntwrk/ledger-v9 ${webLedger}`,
  network: NETWORK,
  secret: mnemonic,
  recipient,
  ledgerParameters,
  now: seconds(now),
  tblock: seconds(tblock),
  sync,
  choices,
  fees,
  transfers,
  feeCases,
};
writeFileSync(join(OUT, "transfer-web-wallet.json"), `${JSON.stringify(fixture, null, 1)}\n`);
writeFileSync(join(OUT, "transfer-state.bin"), state.serialize());
const draftedCount = transfers.filter((t) => t.error === null).length;
const paidCount = feeCases.filter((t) => t.error === null).length;
console.log(`wrote ${join(OUT, "transfer-web-wallet.json")} (${choices.length} coin choices, ${fees.length} fee pools, ${draftedCount} transfers drafted and ${transfers.length - draftedCount} refused, ${feeCases.length} fee cases: ${paidCount} paid and ${feeCases.length - paidCount} refused) and transfer-state.bin`);
