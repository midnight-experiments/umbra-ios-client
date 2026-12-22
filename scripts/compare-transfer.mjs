#!/usr/bin/env node
// Compares the drafts of `umbra-sync --draft` with the web wallet's (`scripts/draft-web-wallet.mts`) for the same
// wallet, height, time and requests. Node 18 or later, no dependency.
//
//   node scripts/compare-transfer.mjs <umbra-sync drafts.json> <web wallet drafts.json>
//
// - The run: the network, the time, both heights and the ledger parameters, equal.
// - Each case: the request and the coins that can be spent, equal; refused by both with the same words, or drafted by
//   both. A drafted case's **inputs** (the coins chosen, their paths and root, the chains that can pay, each one's coin,
//   Night record, paths and roots, the Dust parameters, the end of the grace period, the time) equal field by field; its
//   **review** equal in every figure that does not depend on the ledger's randomness, the chains that pay the fee the
//   same, in the same order, each but the last paying the same share, and the fee within 0.1 %. Not compared: the
//   payment's and the change's commitments (new nonces), the fee's passes, the last chain's share and the unproved
//   transaction's length, which the randomness can move; they are printed. The web wallet's own `draftTransfer` must
//   agree with its steps. A fee the chains that can pay do not cover is refused in each side's own words (the Rust
//   library's and the web wallet's `DustTooLow`): those match when both say the same shortfall, a pool run out or a
//   pool left with chains worth 0.
// Prints each difference and PASS or FAIL; exits 1 on any difference.

import { readFileSync } from "node:fs";

const [swiftPath, webPath] = process.argv.slice(2);
if (swiftPath === undefined || webPath === undefined) {
  process.stderr.write("usage: compare-transfer.mjs <umbra-sync drafts.json> <web wallet drafts.json>\n");
  process.exit(2);
}
const swift = JSON.parse(readFileSync(swiftPath, "utf8"));
const web = JSON.parse(readFileSync(webPath, "utf8"));

let compared = 0;
let failed = 0;
const show = (v) => (typeof v === "string" && v.length > 80 ? `${v.slice(0, 40)}…(${v.length} characters)` : JSON.stringify(v));
/** Compares two JSON values leaf by leaf, each leaf counted. */
function equal(path, a, b) {
  if (a !== null && b !== null && typeof a === "object" && typeof b === "object") {
    if (Array.isArray(a) !== Array.isArray(b)) {
      compared++;
      failed++;
      console.log(`FAIL ${path}: umbra-sync ${show(a)}, web wallet ${show(b)}`);
      return;
    }
    const keys = new Set([...Object.keys(a), ...Object.keys(b)]);
    for (const k of keys) equal(`${path}.${k}`, a[k], b[k]);
    return;
  }
  compared++;
  if (a !== b) {
    failed++;
    console.log(`FAIL ${path}: umbra-sync ${show(a)}, web wallet ${show(b)}`);
  }
}
const check = (what, ok, note = "") => {
  compared++;
  if (!ok) failed++;
  console.log(`${ok ? "ok  " : "FAIL"} ${what}${note === "" ? "" : `: ${note}`}`);
};

for (const k of ["network", "now", "shieldedHeight", "dustHeight", "ledgerParameters"]) equal(k, swift[k], web[k]);
check("the same number of cases", swift.cases.length === web.cases.length, `${swift.cases.length}`);

/** Whether the Rust library's refusal `s` and the web wallet's `w` say the same fee shortfall: the pool run out, or left
 * with chains worth 0 (the choice declined). */
function sameShortfall(s, w) {
  if (typeof s !== "string" || typeof w !== "string") return false;
  const web = /is more than the Dust coins that can pay now hold at the declared time \(\d+ in \d+ Dust coins?(, and \d+ Dust coins? worth 0)?\)$/.exec(w);
  if (web === null) return false;
  const declined = web[1] !== undefined;
  return declined
    ? /^the Dust chains that can pay now do not cover the fee of at least \d+ specks with what their spends add: the \d+ chain\(s\) left are worth 0 at the declared time$/.test(s)
    : /^the Dust chains that can pay now do not cover the fee: \d+ chain\(s\) worth \d+ specks at the declared time, against a fee of at least \d+ specks before what their spends add$/.test(s);
}

/** The review's figures that the ledger's randomness does not move. */
const exactReview = ["tokenType", "amount", "to", "inputs", "change", "rootHeight", "root", "dustHeight", "dustTime", "goodUntil", "ttl"];
let drafted = 0;
let refused = 0;
let largestGap = 0;
for (const [i, s] of swift.cases.entries()) {
  const w = web.cases[i];
  if (w === undefined) break;
  const name = `case ${i} (${s.request.type.slice(0, 8)}… ${s.request.amount})`;
  equal(`${name}.request`, s.request, w.request);
  equal(`${name}.spendable`, s.spendable, w.spendable);
  if (s.error !== null || w.error !== null) {
    refused++;
    check(`${name}: refused by both with the same words, or the same fee shortfall`, s.error === w.error || sameShortfall(s.error, w.error),
      `umbra-sync ${show(s.error)}, web wallet ${show(w.error)}`);
    continue;
  }
  drafted++;
  equal(`${name}.inputs`, s.inputs, w.inputs);
  for (const k of exactReview) equal(`${name}.review.${k}`, s.review[k], w.review[k]);
  equal(`${name}.review.feeChains (the chains)`, s.review.feeChains.map((x) => x.chain), w.review.feeChains.map((x) => x.chain));
  equal(`${name}.review.feeChains (the shares taken whole)`, s.review.feeChains.slice(0, -1).map((x) => x.pays), w.review.feeChains.slice(0, -1).map((x) => x.pays));
  const a = BigInt(s.review.fee);
  const b = BigInt(w.review.fee);
  const gap = Number(a > b ? a - b : b - a) / Number(b);
  largestGap = Math.max(largestGap, gap);
  check(`${name}: the fee within 0.1 %`, gap <= 0.001, `umbra-sync ${a}, web wallet ${b} specks (${(gap * 100).toFixed(4)} %)`);
  check(`${name}: a change commitment exactly when there is change`, (s.review.changeCommitment === null) === (s.review.change === null) && (w.review.changeCommitment === null) === (w.review.change === null));
  check(`${name}: the web wallet's draftTransfer agrees with its steps`, w.draftTransferAgrees === true);
  console.log(`     ${s.inputs.coins.length} coin(s) at ${s.inputs.coins.map((c) => c.position).join(", ")}, change ${s.review.change ?? "none"}, chains ${s.review.feeChains.map((x) => x.chain).join(", ")}; ` +
    `fee passes ${s.review.feeRounds} and ${w.review.feeRounds}; unproved transaction ${s.transactionBytes} and ${w.transactionBytes} bytes (randomness; not compared)`);
}
console.log(`${failed === 0 ? "PASS" : "FAIL"}: ${compared} values and checks, ${failed} differ; ${drafted} drafted, ${refused} refused; the largest fee gap ${(largestGap * 100).toFixed(4)} %`);
process.exit(failed === 0 ? 0 : 1);
