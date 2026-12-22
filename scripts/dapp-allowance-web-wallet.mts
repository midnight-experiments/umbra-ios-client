// dApp transactions whose Dust registration lets NIGHT pay part of the fee (spec 00105, Decisions 10 and 11), and one
// that carries Dust worth its fee at one network's prices and not at another's (Decision 8), written as the fixture
// `Tests/UmbraWalletTests/Fixtures/dapp-allowance.json` that `DappAllowanceTests` and `SpendSyncTests` read, with the
// web wallet's own draft, seal and check of each.
//
//   cd <web wallet clone> && node --import tsx <this repository>/scripts/dapp-allowance-web-wallet.mts <web wallet clone> \
//     <this repository>/Tests/UmbraWalletTests/Fixtures <this repository>/vendor/umbradb/test/private-sync/vectors
//
// Each is the example counter's deploy (`dapp-counter.json`: proved, unbound, no fee) merged with an intent at segment 2:
//
// - `own`: a guaranteed unshielded offer that spends one made-up NIGHT output of the transfer fixture's wallet
//   (`transfer-web-wallet.json`) back to itself, and a Dust registration of that wallet's Night key whose allowance is
//   what that NIGHT generated from its block (a time with milliseconds, which the ledger rounds down) to the
//   registration's time, the fee case's Dust sync's block time: more than the fee, so no chain of the wallet's is taken.
//   Signed with the wallet's Night key; nothing to prove. The web wallet's draft, its seal, its check before the
//   hand-back with the wallet's row and without it, and its refusals of the same transaction with other rows.
// - `foreign`: the same, of a made-up key that is not the wallet's: refused at the draft.
// - `between`: the deploy carrying X specks of the fee case's chain 1 (a Dust spend, mock-proved, as
//   `dapp-carried-web-wallet.mts`), X between its fee at Preview's prices and at Preprod's (the parameters vector).
//
// The ledger's randomness is a fixed stream, so the bytes are the same at every run. Made-up keys and outputs only:
// nothing here is a real wallet's. The web wallet's clone is only read.

import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [WEB, OUT, VECTORS] = process.argv.slice(2);
if (WEB === undefined || OUT === undefined || VECTORS === undefined) {
  throw new Error("usage: dapp-allowance-web-wallet.mts <web wallet clone> <fixtures folder> <vectors folder>");
}
/** The clone whose commit is named (`WEB_GIT`), when the code is run from a copy of it. */
const GIT = process.env.WEB_GIT ?? WEB;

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
const { feeChains, dustLocalState, FEE_BLOCKS_MARGIN } = await web("src/send/dust.ts");
const { draftBalance, carriedDust, readProven, sealBalance, checkHandBack, BalanceRefusal } = await web("src/send/balance.ts");
const { toHex, fromHex, leToBigInt } = await web("src/lib/bytes.ts");
const platform = await nodePlatform();
const { ledger, kernel } = platform;
const webCommit = spawnSync("git", ["-C", GIT, "rev-parse", "--short", "HEAD"], { encoding: "utf8" }).stdout.trim();
const webChanged = spawnSync("git", ["-C", GIT, "diff", "--quiet", "HEAD"]).status !== 0;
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
if (keys.unshieldedVerifyingKey === undefined || keys.dustPublicKey === undefined) throw new Error("the transfer fixture's wallet has no Night or Dust key");
const now = new Date(wallet.now * 1000);
const parameters = ledger.LedgerParameters.deserialize(fromHex(wallet.ledgerParameters));
const vector = JSON.parse(readFileSync(join(VECTORS, "parameters/parameters.json"), "utf8"));
const answerOf = (network: string) => vector.answers.find((a: any) => a.network === network && a.ledger === "v9").answer;
const pricesOf = (network: string) => ledger.LedgerParameters.deserialize(fromHex(answerOf(network).parameters.replace(/^0x/, "")));

// The fee case's Dust as the web wallet's sync holds it (as dapp-carried-web-wallet.mts).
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

const deploy = readProven(ledger, NETWORK, fromHex(counter.deploy));
const segments = [...deploy.intents!.keys()];
if (segments.length !== 1 || segments[0] !== 1) throw new Error(`the deploy's intents are at ${segments.join(", ")}, not at 1 alone`);
const ttl: Date = deploy.intents!.get(1)!.ttl;
const NIGHT: string = ledger.nativeToken().raw;

/** The intent `intent` as segment 2 of a transaction of its own, proved with `prover`, merged with the deploy. */
async function merged(intent: any, prover: any) {
  const part = ledger.Transaction.fromParts(NETWORK, undefined, undefined, intent);
  part.intents = new Map([[2, part.intents!.get(1)!]]);
  return deploy.merge(await part.prove(prover, ledger.CostModel.initialCostModel()));
}
const noProofs = { check: async () => [], prove: async () => { throw new Error("nothing here is proved"); }, lookupKey: async () => undefined };

// ---- `own` and `foreign`: a registration with an allowance ----

/** The registration's time: the fee case's Dust sync's block time, whole seconds. */
const registeredAt = new Date(feeCase.manifest.blockTime);
/** The NIGHT's block, 400.250 s before it: the ledger counts from the second it rounds down to, 401 s. */
const SECONDS = 401n;
const madeAt = new Date(registeredAt.getTime() - 400_250);
const VALUE = 1_000_000_000n;
const rate: bigint = parameters.dust.generationDecayRate;
const ALLOWANCE = SECONDS * VALUE * rate;
if (ALLOWANCE > VALUE * parameters.dust.nightDustRatio) throw new Error("the allowance is above the NIGHT's share of Dust");

/** A made-up NIGHT output of `verifying`'s, spent back to it by an intent that registers it with the allowance. */
function registering(signing: { tag: "schnorr"; value: string }, name: string) {
  const verifying = ledger.signatureVerifyingKey(signing);
  const utxo = { value: VALUE, owner: verifying, type: NIGHT, intentHash: toHex(label(`umbra-ios-client dApp fixture: the NIGHT of ${name}`)), outputNo: 0 };
  const intent = ledger.Intent.new(ttl);
  intent.guaranteedUnshieldedOffer = ledger.UnshieldedOffer.new([utxo], [{ value: VALUE, owner: ledger.addressFromKey(verifying), type: NIGHT }], []);
  const registrations = (signature?: unknown) => [new ledger.DustRegistration("signature", verifying, keys.dustPublicKey, ALLOWANCE, signature)];
  intent.dustActions = new ledger.DustActions("signature", "pre-proof", registeredAt, [], registrations());
  const signature = new ledger.SignatureEnabled(ledger.signData(signing, intent.signatureData(2)));
  intent.guaranteedUnshieldedOffer = intent.guaranteedUnshieldedOffer.addSignatures([signature]);
  intent.dustActions = new ledger.DustActions("signature", "pre-proof", registeredAt, [], registrations(signature));
  return { intent, utxo, verifying };
}

/** The wallet's row of a made-up output, as its unshielded sync keeps one. */
const rowOf = (utxo: { intentHash: string; outputNo: number; value: bigint }, blockTime: string, generates: boolean | undefined) => ({
  intentHash: utxo.intentHash, outputNo: utxo.outputNo, tokenType: NIGHT, value: utxo.value, height: 5, txIndex: 0, blockTime, spentHeight: null, spentTxIndex: null,
  ...(generates === undefined ? {} : { registeredForDustGeneration: generates }),
});

reseed(label("umbra-ios-client dApp fixture: the registration of this wallet's NIGHT"));
const own = registering({ tag: "schnorr", value: toHex(keys.unshieldedSigningKey) }, "this wallet");
if (own.verifying.value !== keys.unshieldedVerifyingKey) throw new Error("the wallet's Night key does not give its verifying key");
const ownTx = await merged(own.intent, noProofs);
reseed(label("umbra-ios-client dApp fixture: the registration of another key's NIGHT"));
const strangerKey = { tag: "schnorr" as const, value: toHex(label("umbra-ios-client dApp fixture: another wallet's Night key")) };
const foreign = registering(strangerKey, "another wallet");
const foreignTx = await merged(foreign.intent, noProofs);
const ownRow = rowOf(own.utxo, madeAt.toISOString(), false);

/** The web wallet's draft of the fee of `bytes` from the fee case's chains, with `outputs` as its rows, under `prices`. */
function webDraft(bytes: Uint8Array, outputs: readonly unknown[], chains = pool, prices = parameters) {
  return draftBalance(ledger, keys, {
    network: NETWORK,
    bytes,
    chains,
    localFor: (from: any) => dustLocalState(ledger, keys, dust, from.chain),
    parameters: prices,
    graceSeconds: BigInt(feeCase.manifest.parameters.dustGracePeriodSeconds),
    ttl: new Date(now.getTime() + 30 * 60 * 1000),
    now,
    outputs,
  });
}
/** The refusal of `body`, as `{ code, reason }`. */
async function refusal(body: () => unknown) {
  try {
    await body();
  } catch (e) {
    if (e instanceof BalanceRefusal) return { code: e.code, reason: e.message };
    return { code: "thrown", reason: e instanceof Error ? `${e.name}: ${e.message}` : String(e) };
  }
  throw new Error("not refused");
}

reseed(label("umbra-ios-client dApp fixture: the web wallet's draft of the registration"));
const ownDraft = webDraft(ownTx.serialize(), [ownRow]);
if (ownDraft.shares.length !== 0 || ownDraft.carried !== ownDraft.fee || ownDraft.fee >= ALLOWANCE) {
  throw new Error(`the web wallet's draft of the registration takes a chain: fee ${ownDraft.fee}, carried ${ownDraft.carried}, allowance ${ALLOWANCE}`);
}
const sealed = await sealBalance(ledger, ownDraft, undefined);
const checkArgs = (outputs: readonly unknown[]) => ({ network: NETWORK, parameters, now, nightKey: keys.unshieldedVerifyingKey, outputs });
await checkHandBack(ledger, sealed, checkArgs([ownRow]));
const withoutRows = await refusal(() => checkHandBack(ledger, sealed, checkArgs([])));
const laterRow = rowOf(own.utxo, new Date(madeAt.getTime() + 1000).toISOString(), false);
const refusals = {
  later: await refusal(() => webDraft(ownTx.serialize(), [laterRow])),
  generating: await refusal(() => webDraft(ownTx.serialize(), [rowOf(own.utxo, madeAt.toISOString(), true)])),
  none: await refusal(() => webDraft(ownTx.serialize(), [])),
  foreign: await refusal(() => webDraft(foreignTx.serialize(), [ownRow])),
};
for (const [name, r] of Object.entries(refusals)) {
  if (r.code !== "InvalidRequest") throw new Error(`the web wallet's refusal "${name}": ${JSON.stringify(r)}`);
}

// ---- `between`: carried Dust worth the fee at Preview's prices, not at Preprod's ----

const preprod = pricesOf("preprod");
const preview = pricesOf("preview");
/** The deploy carrying `carries` specks of chain 1: a spend of its last coin that gives that much to the fee. */
async function carrying(carries: bigint) {
  reseed(label(`umbra-ios-client dApp fixture: the deploy carrying ${carries} specks of chain 1`));
  const from = pool.find((f: any) => f.chain.index === 1);
  const local = dustLocalState(ledger, keys, dust, from.chain);
  const [, spend] = local.spend(keys.dust, local.utxos[0], carries, from.ctime);
  const intent = ledger.Intent.new(ttl);
  intent.dustActions = new ledger.DustActions("signature", "pre-proof", from.ctime, [spend], []);
  const part = ledger.Transaction.fromParts(NETWORK, undefined, undefined, intent);
  const proof = part.mockProve().intents.get(1).dustActions.spends[0].proof.serialize();
  const tx = await merged(intent, { check: async () => [], prove: async () => proof, lookupKey: async () => undefined });
  if (carriedDust(tx, 0n) !== carries) throw new Error(`the deploy carries ${carriedDust(tx, 0n)} specks, not ${carries}`);
  return tx;
}
const feesAt = (tx: any, prices: any): bigint[] => Array.from({ length: 16 }, () => tx.bind().feesWithMargin(prices, FEE_BLOCKS_MARGIN));
const min = (xs: bigint[]) => xs.reduce((a, b) => (a < b ? a : b));
const max = (xs: bigint[]) => xs.reduce((a, b) => (a > b ? a : b));
let X = 1_700_000_000_000_000n;
for (let round = 0; round < 3; round++) {
  const tx = await carrying(X);
  const [low, high] = [max(feesAt(tx, preview)), min(feesAt(tx, preprod))];
  if (low >= high) throw new Error(`the fee at Preview's prices, up to ${low}, is not below the fee at Preprod's, from ${high}`);
  X = ((low + high) / 2n / 10_000_000_000n) * 10_000_000_000n;
}
const betweenTx = await carrying(X);
const atPreview = feesAt(betweenTx, preview);
const atPreprod = feesAt(betweenTx, preprod);
if (!(max(atPreview) < X && X < min(atPreprod))) throw new Error(`X = ${X} is not between ${max(atPreview)} and ${min(atPreprod)}`);
reseed(label("umbra-ios-client dApp fixture: the web wallet's drafts of the deploy carrying X"));
const betweenPreview = webDraft(betweenTx.serialize(), [], [], preview);
const betweenPreprod = await refusal(() => webDraft(betweenTx.serialize(), [], [], preprod));

const fixture = {
  about:
    "The example counter's deploy (dapp-counter.json) merged with an intent at segment 2: a Dust registration whose allowance lets made-up NIGHT of the transfer fixture's wallet (transfer-web-wallet.json) pay the fee (own), the same of another key (foreign), and a Dust spend that carries X specks, worth the fee at Preview's prices and not at Preprod's (between); with the web wallet's draft, seal, check and refusals of each. Written by scripts/dapp-allowance-web-wallet.mts; made-up keys and outputs, nothing secret.",
  madeWith: `the web wallet (umbra-web-client ${webCommit}${webChanged ? " with changes not committed" : ""}) with @midnightntwrk/ledger-v9 ${webLedger}`,
  network: NETWORK,
  feeCase: CASE,
  now: wallet.now,
  night: {
    intentHash: own.utxo.intentHash,
    outputNo: own.utxo.outputNo,
    value: VALUE.toString(),
    blockTime: ownRow.blockTime,
    laterBlockTime: laterRow.blockTime,
    registeredAt: registeredAt.toISOString(),
    seconds: Number(SECONDS),
    allowance: ALLOWANCE.toString(),
    perSecond: (VALUE * rate).toString(),
  },
  own: {
    about: "this wallet's NIGHT registered, its allowance what that NIGHT generated (401 s of it): more than the fee, so no chain is taken",
    transaction: toHex(ownTx.serialize()),
    web: { fee: ownDraft.fee.toString(), carried: ownDraft.carried.toString(), passes: ownDraft.passes, feeChains: [], sealed: true, checked: true, withoutRows },
    refusals,
  },
  foreign: {
    about: "another key's NIGHT registered with the same allowance: refused at the draft",
    transaction: toHex(foreignTx.serialize()),
    key: foreign.verifying.value,
  },
  between: {
    about: "the deploy carrying X specks of chain 1: more than its fee at Preview's prices, less than at Preprod's (vectors/parameters/parameters.json, the first v9 answer of each)",
    transaction: toHex(betweenTx.serialize()),
    carries: X.toString(),
    fees: { preview: [min(atPreview).toString(), max(atPreview).toString()], preprod: [min(atPreprod).toString(), max(atPreprod).toString()] },
    web: { preview: { fee: betweenPreview.fee.toString(), carried: betweenPreview.carried.toString(), passes: betweenPreview.passes }, preprod: betweenPreprod },
  },
};
writeFileSync(join(OUT, "dapp-allowance.json"), `${JSON.stringify(fixture, null, 1)}\n`);
console.log(`wrote ${join(OUT, "dapp-allowance.json")}: own ${JSON.stringify(fixture.own.web)}; refusals ${JSON.stringify(refusals)}; between ${JSON.stringify(fixture.between.fees)} X ${X}`);
