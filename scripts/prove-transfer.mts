// The transfers the Swift side drafted for the synthetic chain's made-up wallet (`TransferTests` with
// `UMBRA_TRANSFER_RUNS`), read by the prover's ledger package, proved by a local proof server and judged by a native
// ledger verifier: the check that what Swift assembles is a transaction the chain would take. Made-up keys only: the
// unproved transactions it reads, and the proved ones it writes, are public. A test wallet's transaction is never given
// to it (nor to any server).
//
//   node --import <web wallet>/node_modules/tsx/dist/esm/index.mjs scripts/prove-transfer.mts --web-wallet <clone> \
//     --ledger <the @midnightntwrk/ledger-v9 1.0.2 package folder> --runs <folder> --state Tests/UmbraWalletTests/Fixtures/transfer-state.bin \
//     --prove http://127.0.0.1:<port> --verifier <verify_synthetic>
//
// For each `swift-case-<n>.unproven.bin` of `--runs` (and `swift-reviews.json` beside them, which gives the time the
// chain's block is made at):
// 1. read by the package (`Transaction.deserialize("signature", "pre-proof", "pre-binding", …)`), the bytes written back
//    the same, well formed against the synthetic state with balancing enforced; the fee of its review covers the
//    transaction's own `feesWithMargin(parameters, 5)`;
// 2. proved through the web wallet's own `proofServer` provider (`src/send/prove.ts`: the server's `/prove`), bound,
//    written as `swift-case-<n>.proved.bin`, with 8 copies each with one byte changed;
// 3. the native verifier (`verify_synthetic`: the ledger crate with `proof-verifying`) given the state, the block's time
//    and every file: each proved transaction accepted and applied, each changed copy refused (`swift-verify.json`).
// Prints PASS or FAIL; exits 1 on any failure.

import { spawnSync } from "node:child_process";
import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { parseArgs } from "node:util";
import { pathToFileURL } from "node:url";

const { values } = parseArgs({
  options: {
    "web-wallet": { type: "string" },
    ledger: { type: "string" },
    runs: { type: "string" },
    state: { type: "string" },
    prove: { type: "string" },
    verifier: { type: "string" },
  },
});
const { "web-wallet": WEB, ledger: LEDGER, runs: RUNS, state: STATE, prove: PROVER, verifier: VERIFIER } = values;
if ([WEB, LEDGER, RUNS, STATE, PROVER, VERIFIER].some((v) => v === undefined)) {
  throw new Error("usage: prove-transfer.mts --web-wallet <clone> --ledger <package folder> --runs <folder> --state <state.bin> --prove <url> --verifier <path>");
}
const version = JSON.parse(readFileSync(join(LEDGER!, "package.json"), "utf8")).version;
if (version !== "1.0.2") throw new Error(`the ledger package is ${version}, not the prover's 1.0.2`);
const ledger = await import(pathToFileURL(join(LEDGER!, "midnight_ledger_wasm_v9_fs.js")).href);
const { proofServer } = await import(pathToFileURL(join(WEB!, "src/send/prove.ts")).href);
const { toHex } = await import(pathToFileURL(join(WEB!, "src/lib/bytes.ts")).href);

let checks = 0;
let failed = 0;
const check = (what: string, ok: boolean, note = "") => {
  checks++;
  if (!ok) failed++;
  console.log(`${ok ? "ok  " : "FAIL"} ${what}${note === "" ? "" : `: ${note}`}`);
};

const reviews = JSON.parse(readFileSync(join(RUNS!, "swift-reviews.json"), "utf8"));
const tblock = new Date(Number(reviews.tblock) * 1000);
const state = ledger.LedgerState.deserialize(readFileSync(STATE!));
const files: string[] = [];
const names = readdirSync(RUNS!).filter((f) => /^swift-case-\d+\.unproven\.bin$/.test(f)).sort((a, b) => parseInt(a.slice(11), 10) - parseInt(b.slice(11), 10));
check("the drafts to prove", names.length === reviews.cases.length && names.length > 0, `${names.length} files, ${reviews.cases.length} reviews`);
const proofs: Record<string, unknown>[] = [];
for (const name of names) {
  const n = Number(name.match(/\d+/)![0]);
  const review = reviews.cases.find((c: any) => c.case === n).review;
  const bytes = new Uint8Array(readFileSync(join(RUNS!, name)));
  const tx = ledger.Transaction.deserialize("signature", "pre-proof", "pre-binding", bytes);
  check(`case ${n}: read by ledger-v9 ${version}, the bytes written back`, toHex(tx.serialize()) === toHex(bytes), `${bytes.length} bytes`);
  const strictness = new ledger.WellFormedStrictness();
  strictness.enforceBalancing = true;
  try {
    tx.wellFormed(state, strictness, tblock);
    check(`case ${n}: well formed against the synthetic state, balancing enforced`, true);
  } catch (error) {
    check(`case ${n}: well formed against the synthetic state`, false, String((error as Error)?.message ?? error).slice(0, 300));
  }
  const own = tx.eraseProofs().feesWithMargin(state.parameters, 5);
  check(`case ${n}: the review's fee covers the transaction's own feesWithMargin(5)`, BigInt(review.fee) >= own, `${review.fee} against ${own}`);

  const calls: { circuit: string; ms: number }[] = [];
  const started = performance.now();
  const proved = (await tx.prove(proofServer(ledger, fetch, PROVER!, () => performance.now(), calls), ledger.CostModel.initialCostModel())).bind();
  const out = proved.serialize();
  const ms = Math.round(performance.now() - started);
  const file = join(RUNS!, `swift-case-${n}.proved.bin`);
  writeFileSync(file, out);
  files.push(file);
  proofs.push({ case: n, ms, proofs: calls.map((c) => c.circuit.replace(/^midnight\//, "")), bytes: out.length });
  console.log(`     case ${n}: proved by ${PROVER} in ${ms} ms (${calls.map((c) => c.circuit.replace(/^midnight\//, "")).join(", ")}), ${out.length} bytes`);
  for (let k = 1; k <= 8; k++) {
    const copy = Uint8Array.from(out);
    const at = Math.floor((copy.length * k) / 9);
    copy[at] ^= 0x01;
    const changed = join(RUNS!, `swift-case-${n}.corrupt-${at}.bin`);
    writeFileSync(changed, copy);
    files.push(changed);
  }
}
const verdicts = spawnSync(VERIFIER!, [STATE!, String(Math.floor(tblock.getTime() / 1000)), "1", ...files], { encoding: "utf8", maxBuffer: 64 << 20 });
if (verdicts.status !== 0) throw new Error(`the native verifier failed: ${verdicts.stderr}`);
const lines = verdicts.stdout.trim().split("\n").map((l) => JSON.parse(l));
writeFileSync(join(RUNS!, "swift-verify.json"), `${JSON.stringify({ state: STATE, tblock: Math.floor(tblock.getTime() / 1000), proofs, verdicts: lines }, null, 1)}\n`);
let accepted = 0;
let refused = 0;
for (const v of lines) {
  const corrupt = v.file.includes(".corrupt-");
  const ok = v.deserialized && v.wellFormed && v.apply === "success";
  if (corrupt && !ok) refused++;
  if (!corrupt && ok) accepted++;
  check(`native verifier, ${v.file.split("/").pop()}: ${corrupt ? "refused" : "accepted and applied"}`, corrupt ? !ok : ok, ok ? "accepted" : (v.error ?? v.apply ?? "not deserialized"));
}
console.log(`${failed === 0 ? "PASS" : "FAIL"}: ${checks} checks, ${failed} failed; ${accepted} proved transactions accepted and applied, ${refused} changed copies refused`);
process.exit(failed === 0 ? 0 : 1);
