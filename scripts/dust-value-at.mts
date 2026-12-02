// The web wallet's value of each Dust chain of a reading of `scripts/headless-sync.ts --out`, at given times, for
// comparing it with a reading of `umbra-sync`: the web wallet's view values the Dust at the moment it is made, and its
// script takes no time. Computed with the web wallet's own functions from the chains of its reading, as its `view(now)`
// computes them (`src/wallet.ts`): `chainValue` and `generationInfo` of `src/sync/dust.ts`, `dustParameters` of the
// pinned `mod-dust` manifest, and the ledger package of its Node platform. The web wallet's clone is only read.
//
//   cd <web wallet clone> && node --import tsx <this repository>/scripts/dust-value-at.mts <web wallet clone> \
//     <headless-sync.json> <the pinned mod-dust manifest> <time>… > valuation.json
//
// A time is `2026-12-01T01:42:30.123Z` or milliseconds since 1970. Writes JSON: { owner, check, times }, where
// `times` holds, for each time given, the balance and each chain's value and gain in a second; and `check` the same
// recomputed at the reading's own `dust.at`, compared with the reading's own values: the recomputation must give what
// the web wallet gave (`check.equal`).
//
// The record a chain's generation is read from (`generationInfo` takes a first-coin record) is put together from the
// reading's fields: the Night's initial nonce (`backingNight`), its value and its spent time, the three fields
// `generationInfo` reads; the record's other fields are not in the reading and not read. The owner, the wallet's Dust
// public key, is read back from the reading's Dust address (bech32m of its SCALE compact encoding).

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [web, readingPath, manifestPath, ...times] = process.argv.slice(2);
if (web === undefined || readingPath === undefined || manifestPath === undefined) {
  process.stderr.write("usage: dust-value-at.mts <web wallet clone> <headless-sync.json> <mod-dust manifest> <time>…\n");
  process.exit(2);
}
const load = (path: string) => import(pathToFileURL(join(web, path)).href);
const { chainValue, dustParameters, generationInfo } = await load("src/sync/dust.ts");
const { firstCoinRecord } = await load("src/lib/umbradb.ts");
const { nodePlatform } = await load("src/platform/node.ts");
const { ledger } = await nodePlatform();

const reading = JSON.parse(readFileSync(readingPath, "utf8"));
const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
const dust = reading.view.dust;
if (dust === null || dust === undefined) {
  process.stdout.write(`${JSON.stringify({ owner: null, check: { at: null, equal: true, differences: [] }, times: [] })}\n`);
  process.exit(0);
}
if (dust.height !== manifest.height) throw new Error(`the reading's Dust height ${dust.height} is not the pinned manifest's ${manifest.height}`);

// The Dust address: bech32m (checked) of the key's SCALE compact encoding.
const CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l";
function polymod(values: number[]): number {
  const generators = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  let chk = 1;
  for (const v of values) {
    const top = chk >>> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (let i = 0; i < 5; i++) if ((top >>> i) & 1) chk ^= generators[i]!;
  }
  return chk >>> 0;
}
function bech32mBytes(text: string): Uint8Array {
  const at = text.lastIndexOf("1");
  const hrp = text.slice(0, at);
  const data = [...text.slice(at + 1)].map((c) => CHARSET.indexOf(c));
  if (data.some((d) => d < 0)) throw new Error("not a bech32m string");
  const expanded = [...[...hrp].map((c) => c.charCodeAt(0) >> 5), 0, ...[...hrp].map((c) => c.charCodeAt(0) & 31)];
  if (polymod([...expanded, ...data]) !== 0x2bc830a3) throw new Error("the address's bech32m checksum does not hold");
  let acc = 0;
  let bits = 0;
  const out: number[] = [];
  for (const d of data.slice(0, -6)) {
    acc = (acc << 5) | d;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.push((acc >> bits) & 0xff);
    }
  }
  return Uint8Array.from(out);
}
function scaleCompactValue(bytes: Uint8Array): bigint {
  const mode = bytes[0]! & 3;
  const le = (b: Uint8Array): bigint => b.reduceRight((acc, x) => (acc << 8n) | BigInt(x), 0n);
  if (mode === 0) return BigInt(bytes[0]! >> 2);
  if (mode === 1) return le(bytes.subarray(0, 2)) >> 2n;
  if (mode === 2) return le(bytes.subarray(0, 4)) >> 2n;
  return le(bytes.subarray(1, 1 + (bytes[0]! >> 2) + 4));
}
const owner = scaleCompactValue(bech32mBytes(reading.view.addresses.dust));

const fromHex = (hex: string): Uint8Array => Uint8Array.from(hex.match(/../g)!.map((b) => parseInt(b, 16)));
const parameters = dustParameters(ledger, manifest);

/** Each chain's value and gain in a second at `ms`, as the web wallet's `view(new Date(ms))` computes them. */
function valueAt(ms: number) {
  const now = new Date(ms);
  let balance = 0n;
  const chains = dust.chains.map((c: Record<string, string | number | null>) => {
    const record = firstCoinRecord({
      initialNonce: fromHex(c.backingNight as string),
      initialValue: 0n,
      creationTime: BigInt(Math.floor(Date.parse(c.ctime as string) / 1000)),
      position: BigInt(c.firstPosition as number),
      nightValue: BigInt(c.nightValue as string),
      spentTime: c.nightSpentTime === null ? null : BigInt(c.nightSpentTime as string),
    });
    const chain = { last: { ctime: Date.parse(c.ctime as string), initialValue: BigInt(c.initialValue as string) }, record };
    const value: bigint = chainValue(ledger, owner, chain, now, parameters);
    balance += value;
    const perSecond: bigint = ledger.updatedValue(now, 0n, generationInfo(owner, record), new Date(now.getTime() + 1000), parameters);
    return { index: c.index, value: value.toString(), perSecond: perSecond.toString() };
  });
  return { at: now.toISOString(), balance: balance.toString(), chains };
}

const own = valueAt(Date.parse(dust.at));
const differences: string[] = [];
if (own.balance !== dust.balance) differences.push(`balance ${own.balance} recomputed, ${dust.balance} in the reading`);
for (const [i, c] of own.chains.entries()) {
  const r = dust.chains[i];
  if (c.value !== r.value) differences.push(`chain ${c.index} value ${c.value} recomputed, ${r.value} in the reading`);
  if (c.perSecond !== r.perSecond) differences.push(`chain ${c.index} perSecond ${c.perSecond} recomputed, ${r.perSecond} in the reading`);
}
const out = {
  owner: owner.toString(16),
  check: { at: dust.at, equal: differences.length === 0, differences },
  times: times.map((t) => valueAt(/^\d+$/.test(t) ? Number(t) : Date.parse(t))),
};
process.stdout.write(`${JSON.stringify(out, null, 2)}\n`);
