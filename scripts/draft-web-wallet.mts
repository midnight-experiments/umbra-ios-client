// The web wallet's draft of the same transfers as an `umbra-sync --draft` run, for comparing the two
// (`scripts/compare-transfer.sh`): the web wallet syncs with its own code through the same server (the stand-in pinned
// at one height), then, for each case of umbra-sync's `--draft-out` file (the same request, at the same time), runs the
// steps of its `draftTransfer` (`src/send/transfer.ts`) up to the unproved transaction, and `draftTransfer` itself,
// whose figures must be the steps'. It writes what each transfer took and its review in the JSON `umbra-sync` writes
// (`Sources/UmbraWallet/Send/TransferJSON.swift`).
//
//   cd <web wallet clone> && node --import tsx <this repository>/scripts/draft-web-wallet.mts <web wallet clone> \
//     --server URL --env NAME --padding P --cases <umbra-sync's --draft-out> --out FILE [--genesis HEX]
//
// The mnemonic is read from the environment variable `--env` names and handed to the web wallet's code in memory; it
// is never printed or written. **The unproved transactions are secrets**: each one is held in memory only, its length
// measured and its bytes zeroed; nothing of it is written but the length. Nothing is proved, sent or submitted, and
// the web wallet's clone is only read.

import { writeFileSync } from "node:fs";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { parseArgs } from "node:util";
import { pathToFileURL } from "node:url";

const web = process.argv[2];
if (web === undefined || web.startsWith("--")) {
  process.stderr.write("usage: draft-web-wallet.mts <web wallet clone> --server URL --env NAME --padding P --cases FILE --out FILE\n");
  process.exit(2);
}
const { values } = parseArgs({
  args: process.argv.slice(3),
  options: {
    server: { type: "string", default: "http://127.0.0.1:10540" },
    env: { type: "string", default: "PSS_MNEMONIC_A" },
    padding: { type: "string", default: "pow2" },
    genesis: { type: "string" },
    cases: { type: "string" },
    out: { type: "string" },
  },
});
if (values.cases === undefined || values.out === undefined) {
  process.stderr.write("--cases and --out are needed\n");
  process.exit(2);
}
const secret = process.env[values.env];
if (secret === undefined || secret.trim() === "") {
  process.stderr.write(`the environment variable ${values.env} holds no mnemonic\n`);
  process.exit(2);
}

const load = (path: string) => import(pathToFileURL(join(web, path)).href);
const { nodePlatform } = await load("src/platform/node.ts");
const { PREPROD_GENESIS, Wallet } = await load("src/wallet.ts");
const { chooseCoins, coinPath, decodeShieldedAddress, shieldedTransfer, spendable } = await load("src/send/shielded.ts");
const { dustLocalState, feeChains, payFeeWithDust } = await load("src/send/dust.ts");
const { draftTransfer } = await load("src/send/transfer.ts");
const { generationInfo } = await load("src/sync/dust.ts");
const { bigIntToLe, fromHex, toHex } = await load("src/lib/bytes.ts");

const given = JSON.parse(readFileSync(values.cases, "utf8"));
const NOW: number = Number(given.now);
const platform = await nodePlatform();
const { ledger, kernel } = platform;
const wallet = await Wallet.open(platform, values.server, secret, { expectedGenesis: values.genesis ?? PREPROD_GENESIS, padding: values.padding, network: given.network });
const report = await wallet.sync();
if (report.error !== undefined) {
  process.stderr.write(`the sync failed: ${report.error}\n`);
  process.exit(1);
}
const keys = wallet.keys;
const network: string = wallet.network;

/** How long the transfer's intent stays valid, as `transfer.ts`'s `INTENT_TTL_MS`. */
const INTENT_TTL_MS = 30 * 60 * 1000;
const seconds = (ms: number): number => Math.floor(ms / 1000);
const le32 = (x: bigint): string => toHex(bigIntToLe(x, 32));
const realNow = Date.now;

/** The steps of `draftTransfer` (and `reviewSend`'s check of the parameters) for one request, at `NOW`. */
function steps(request: { type: string; amount: bigint; to: string }) {
  const hex = wallet.parameters?.parameters;
  if (typeof hex !== "string") throw new Error("the server gave no ledger parameters: the fee cannot be priced");
  const dust = wallet.dust;
  if (dust === undefined) throw new Error("the wallet has no Dust key: it cannot pay a fee");
  const manifest = wallet.shielded.state.manifest;
  const dustManifest = dust.state.manifest;
  if (manifest === null || dustManifest === null) throw new Error("the wallet has not synced yet");

  // The coins, their paths, the payment and the change.
  const recipient = decodeShieldedAddress(request.to, network);
  const coins = chooseCoins(spendable(wallet.shielded, request.type), request.amount);
  const paths = coins.map((c: any) => coinPath(kernel, wallet.shielded, c));
  const transfer = shieldedTransfer(ledger, kernel, keys, wallet.shielded, { coins, recipient, amount: request.amount });
  const base = ledger.Transaction.fromParts(network, transfer.offer);

  // The fee: every Dust chain that can pay now; `payFeeWithDust` chooses among them as midnight-wallet does.
  const chains = feeChains(ledger, keys, dust);
  const first = chains[0];
  if (first === undefined) throw new Error("no Dust coin of this wallet can pay a fee now: it holds none, or each pays a transfer already sent");
  const grace = Number(dustManifest.parameters.dustGracePeriodSeconds) * 1000;
  const goodUntil = first.ctime.getTime() + grace;
  if (Date.now() > goodUntil - 60_000) throw new Error(`the Dust paths are of ${first.ctime.toISOString()}, too old for the chain to take a spend dated then: sync again`);
  const localFor = (from: any) => dustLocalState(ledger, keys, dust, from.chain);
  const parameters = ledger.LedgerParameters.deserialize(fromHex(hex.replace(/^0x/, "")));
  const ttl = new Date(Date.now() + INTENT_TTL_MS);
  const paid = payFeeWithDust(ledger, keys, { network, base, chains, localFor, ttl, parameters });
  // The unproved transaction: its length only; its bytes zeroed.
  const bytes: Uint8Array = paid.transaction.serialize();
  const size = bytes.length;
  bytes.fill(0);

  const owner: bigint = keys.dustPublicKey;
  const p = dustManifest.parameters;
  const dustOf = (from: any) => {
    const chain = from.chain;
    const info = generationInfo(owner, chain.record);
    return {
      coin: { initialValue: chain.last.initialValue.toString(), owner: le32(owner), nonce: le32(chain.last.nonce), seq: chain.last.seq, ctime: seconds(chain.last.ctime), backingNight: chain.last.backingNight, mtIndex: chain.last.mtIndex },
      generationInfo: { value: info.value.toString(), owner: le32(info.owner), nonce: info.nonce, dtime: info.dtime === undefined ? null : seconds(info.dtime.getTime()) },
      generationIndex: chain.index,
      commitmentSiblings: chain.commitmentPath.map((s: Uint8Array) => toHex(s)),
      generationSiblings: chain.generationPath.map((s: Uint8Array) => toHex(s)),
      commitmentRoot: dustManifest.names.paths.root,
      generationRoot: dustManifest.names["generation-paths"].root,
      height: from.height,
      blockTime: seconds(from.ctime.getTime()),
      parameters: { nightDustRatio: String(p.nightDustRatio), generationDecayRate: Number(p.generationDecayRate), dustGracePeriodSeconds: String(p.dustGracePeriodSeconds) },
    };
  };
  const inputs = {
    request: { type: request.type, amount: request.amount.toString(), to: request.to },
    coins: coins.map((c: any) => ({ position: c.position, value: c.value.toString(), commitment: c.commitment, nullifier: c.nullifier })),
    paths: paths.map((path: any, i: number) => ({ position: coins[i].position, siblings: path.siblings.map((s: Uint8Array) => toHex(s)), root: toHex(path.root) })),
    root: transfer.root,
    rootHeight: transfer.rootHeight,
    feeChains: chains.map((f: any) => ({ index: f.chain.index, value: f.value.toString(), ctime: seconds(f.ctime.getTime()), height: f.height })),
    dust: chains.map(dustOf),
    goodUntil: seconds(goodUntil),
    now: NOW,
  };
  const review = {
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
    dustTime: seconds(first.ctime.getTime()),
    goodUntil: seconds(goodUntil),
    ttl: seconds(ttl.getTime()),
  };
  return { inputs, review, size };
}

const cases = [];
let out = `the web wallet synced at heights ${wallet.shielded.state.manifest?.height} and ${wallet.dust?.state.manifest?.height}; drafts at ${NOW}:\n`;
for (const c of given.cases) {
  const request = { type: c.request.type, amount: BigInt(c.request.amount), to: c.request.to };
  const result: Record<string, unknown> = { request: c.request, spendable: spendable(wallet.shielded, request.type).map((x: any) => x.position) };
  Date.now = () => NOW * 1000;
  try {
    const made = steps(request);
    // `draftTransfer` itself, at the same time: its figures must be the steps' (the fee within 0.1 %: the randomness
    // moves the transaction's size, and so the fee, a little; so the chains that pay, and each one's share but the
    // last, which pays the rest of the fee).
    const draft = await draftTransfer({ ...platform, now: () => 0 }, keys, wallet.shielded, wallet.dust, { network, prover: "http://127.0.0.1:1" },
      request, wallet.parameters.parameters);
    const figures = draft.review;
    const expected = {
      type: made.review.tokenType, amount: made.review.amount, to: made.review.to, inputs: made.review.inputs.map((i: any) => ({ position: i.position, value: i.value })),
      change: made.review.change, rootHeight: made.review.rootHeight, feeChains: made.review.feeChains.map((s: any) => s.chain),
      wholeShares: made.review.feeChains.slice(0, -1).map((s: any) => s.pays), dustHeight: made.review.dustHeight,
      dustTime: new Date(made.review.dustTime * 1000).toISOString(), goodUntil: new Date(made.review.goodUntil * 1000).toISOString(),
    };
    const got = {
      type: figures.type, amount: figures.amount, to: figures.to, inputs: figures.inputs, change: figures.change, rootHeight: figures.rootHeight,
      feeChains: figures.feeChains.map((s: any) => s.chain), wholeShares: figures.feeChains.slice(0, -1).map((s: any) => s.pays),
      dustHeight: figures.dustHeight, dustTime: figures.dustTime, goodUntil: figures.goodUntil,
    };
    const feeGap = Math.abs(Number(BigInt(figures.fee) - BigInt(made.review.fee))) / Number(made.review.fee);
    result.draftTransferAgrees = JSON.stringify(got) === JSON.stringify(expected) && feeGap <= 0.001;
    Object.assign(result, { inputs: made.inputs, review: made.review, transactionBytes: made.size, error: null });
    out += `  ${request.type.slice(0, 8)}… ${request.amount}: ${made.inputs.coins.length} coin(s), change ${made.review.change ?? "none"}, fee ${made.review.fee} in ${made.review.feeRounds} passes from chains ${made.review.feeChains.map((s: any) => s.chain).join(", ")}; unproved transaction ${made.size} bytes (not kept); draftTransfer's figures ${result.draftTransferAgrees ? "the same" : "DIFFER"}\n`;
  } catch (error) {
    result.error = error instanceof Error ? error.message : String(error);
    out += `  ${request.type.slice(0, 8)}… ${request.amount}: refused: ${result.error}\n`;
  } finally {
    Date.now = realNow;
  }
  cases.push(result);
}
const record = {
  side: "web wallet",
  network,
  now: NOW,
  shieldedHeight: wallet.shielded.state.manifest?.height ?? null,
  dustHeight: wallet.dust?.state.manifest?.height ?? null,
  ledgerParameters: typeof wallet.parameters?.parameters === "string" ? wallet.parameters.parameters.replace(/^0x/, "") : null,
  cases,
};
writeFileSync(values.out, `${JSON.stringify(record, null, 1)}\n`);
process.stdout.write(`${out}written ${values.out}\n`);
wallet.close();
process.exit(0);
