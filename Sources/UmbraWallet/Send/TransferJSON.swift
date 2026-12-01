// A transfer's inputs and review as JSON, for comparing them with the web wallet's (`scripts/compare-transfer.mjs`):
// public values only. Bytes are lowercase hex (field elements 32 bytes little-endian, as the web wallet's
// `toHex(bigIntToLe(x, 32))`), values that can pass 2^53 decimal strings, times seconds since 1970. The unproved
// transaction is not here: a caller may write its length, never its bytes.

import Foundation
import PsClient
import UmbraClient

private func hexList(_ list: [Data]) -> JSONValue { .array(list.map { .string(Bytes.hex($0)) }) }
private func int(_ value: Int) -> JSONValue { .number(JSONNumber(value)) }
private func int(_ value: UInt64) -> JSONValue { .number(JSONNumber(text: String(value))) }

extension TransferInputs {
    /// The inputs as JSON: the request, the coins chosen and their paths, the root and its height, the chain that pays
    /// with its coin, its Night record and both paths and roots, the grace period's end, the time. The ledger parameters
    /// are left to the caller (the same for every transfer of a sync).
    public var json: JSONValue {
        let d = dust
        return .object([
            ("request", .object([("type", .string(Bytes.hex(request.tokenType))), ("amount", .string(request.amount)), ("to", .string(request.to))])),
            ("coins", .array(coins.map { c in
                .object([("position", int(c.position)), ("value", .string(c.value)), ("commitment", .string(c.commitment)), ("nullifier", .string(c.nullifier))])
            })),
            ("paths", .array(paths.map { p in
                .object([("position", int(p.position)), ("siblings", .array(p.siblings.map { .string(Bytes.hex($0)) })), ("root", .string(Bytes.hex(p.root)))])
            })),
            ("root", .string(Bytes.hex(shielded.root))),
            ("rootHeight", int(shielded.height)),
            ("feeChain", .object([("index", int(feeChain.chain.index)), ("value", .string(feeChain.value)), ("ctime", int(feeChain.ctime)),
                                  ("height", int(feeChain.height))])),
            ("dust", .object([
                ("coin", .object([("initialValue", .string(d.coin.initialValue)), ("owner", .string(Bytes.hex(d.coin.owner))),
                                  ("nonce", .string(Bytes.hex(d.coin.nonce))), ("seq", int(Int(d.coin.seq))), ("ctime", int(d.coin.ctime)),
                                  ("backingNight", .string(Bytes.hex(d.coin.backingNight))), ("mtIndex", int(d.coin.mtIndex))])),
                ("generationInfo", .object([("value", .string(d.generationInfo.value)), ("owner", .string(Bytes.hex(d.generationInfo.owner))),
                                            ("nonce", .string(Bytes.hex(d.generationInfo.nonce))), ("dtime", d.generationInfo.dtime.map { int($0) } ?? .null)])),
                ("generationIndex", int(d.generationIndex)),
                ("commitmentSiblings", hexList(d.commitmentSiblings)),
                ("generationSiblings", hexList(d.generationSiblings)),
                ("commitmentRoot", .string(Bytes.hex(d.commitmentRoot))),
                ("generationRoot", .string(Bytes.hex(d.generationRoot))),
                ("height", int(d.height)),
                ("blockTime", int(d.blockTime)),
                ("parameters", .object([("nightDustRatio", .string(String(d.parameters.nightDustRatio))),
                                        ("generationDecayRate", int(Int(d.parameters.generationDecayRate))),
                                        ("dustGracePeriodSeconds", .string(String(d.parameters.dustGracePeriodSeconds)))])),
            ])),
            ("goodUntil", int(goodUntil)),
            ("now", int(now)),
        ])
    }
}

extension TransferReview {
    /// The review as JSON, the names of the Rust library's record (the web wallet's `TransferReview` figures and what
    /// `shieldedTransfer` and `payFeeWithDust` return beside them).
    public var json: JSONValue {
        .object([
            ("tokenType", .string(Bytes.hex(tokenType))), ("amount", .string(amount)), ("to", .string(to)),
            ("inputs", .array(inputs.map { i in .object([("position", int(i.position)), ("value", .string(i.value)), ("nullifier", .string(Bytes.hex(i.nullifier)))]) })),
            ("paymentCommitment", .string(Bytes.hex(paymentCommitment))),
            ("change", change.map { .string($0) } ?? .null),
            ("changeCommitment", changeCommitment.map { .string(Bytes.hex($0)) } ?? .null),
            ("rootHeight", int(rootHeight)), ("root", .string(Bytes.hex(root))),
            ("fee", .string(fee)), ("feeRounds", int(Int(feeRounds))), ("feeChain", int(feeChain)),
            ("dustHeight", int(dustHeight)), ("dustTime", int(dustTime)), ("goodUntil", int(goodUntil)), ("ttl", int(ttl)),
        ])
    }
}
