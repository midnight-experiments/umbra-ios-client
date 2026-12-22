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

extension DustFee {
    /// A chain's coin, Night record, both paths and roots, the height, block time and Dust parameters, as a draft takes
    /// them.
    public var json: JSONValue {
        .object([
            ("coin", .object([("initialValue", .string(coin.initialValue)), ("owner", .string(Bytes.hex(coin.owner))),
                              ("nonce", .string(Bytes.hex(coin.nonce))), ("seq", int(Int(coin.seq))), ("ctime", int(coin.ctime)),
                              ("backingNight", .string(Bytes.hex(coin.backingNight))), ("mtIndex", int(coin.mtIndex))])),
            ("generationInfo", .object([("value", .string(generationInfo.value)), ("owner", .string(Bytes.hex(generationInfo.owner))),
                                        ("nonce", .string(Bytes.hex(generationInfo.nonce))), ("dtime", generationInfo.dtime.map { int($0) } ?? .null)])),
            ("generationIndex", int(generationIndex)),
            ("commitmentSiblings", hexList(commitmentSiblings)),
            ("generationSiblings", hexList(generationSiblings)),
            ("commitmentRoot", .string(Bytes.hex(commitmentRoot))),
            ("generationRoot", .string(Bytes.hex(generationRoot))),
            ("height", int(height)),
            ("blockTime", int(blockTime)),
            ("parameters", .object([("nightDustRatio", .string(String(parameters.nightDustRatio))),
                                    ("generationDecayRate", int(Int(parameters.generationDecayRate))),
                                    ("dustGracePeriodSeconds", .string(String(parameters.dustGracePeriodSeconds)))])),
        ])
    }
}

extension FeeChain {
    /// A chain that can pay: its generation index, its value at the declared time, that time and the height.
    public var json: JSONValue {
        .object([("index", int(chain.index)), ("value", .string(value)), ("ctime", int(ctime)), ("height", int(height))])
    }
}

extension TransferInputs {
    /// The inputs as JSON: the request, the coins chosen and their paths, the root and its height, the chains that can
    /// pay, each with its coin, Night record and both paths and roots, the grace period's end, the time. The ledger
    /// parameters are left to the caller (the same for every transfer of a sync).
    public var json: JSONValue {
        .object([
            ("request", .object([("type", .string(Bytes.hex(request.tokenType))), ("amount", .string(request.amount)), ("to", .string(request.to))])),
            ("coins", .array(coins.map { c in
                .object([("position", int(c.position)), ("value", .string(c.value)), ("commitment", .string(c.commitment)), ("nullifier", .string(c.nullifier))])
            })),
            ("paths", .array(paths.map { p in
                .object([("position", int(p.position)), ("siblings", .array(p.siblings.map { .string(Bytes.hex($0)) })), ("root", .string(Bytes.hex(p.root)))])
            })),
            ("root", .string(Bytes.hex(shielded.root))),
            ("rootHeight", int(shielded.height)),
            ("feeChains", .array(feeChains.map(\.json))),
            ("dust", .array(dust.map(\.json))),
            ("goodUntil", int(goodUntil)),
            ("now", int(now)),
        ])
    }
}

extension TransferReview {
    /// The review as JSON, the names of the Rust library's record (the web wallet's `TransferReview` figures and what
    /// `shieldedTransfer` and `payFeeWithDust` return beside them): `feeRounds` the choice's passes, `feeChains` the
    /// chains that pay in the order taken, each with what it pays.
    public var json: JSONValue {
        .object([
            ("tokenType", .string(Bytes.hex(tokenType))), ("amount", .string(amount)), ("to", .string(to)),
            ("inputs", .array(inputs.map { i in .object([("position", int(i.position)), ("value", .string(i.value)), ("nullifier", .string(Bytes.hex(i.nullifier)))]) })),
            ("paymentCommitment", .string(Bytes.hex(paymentCommitment))),
            ("change", change.map { .string($0) } ?? .null),
            ("changeCommitment", changeCommitment.map { .string(Bytes.hex($0)) } ?? .null),
            ("rootHeight", int(rootHeight)), ("root", .string(Bytes.hex(root))),
            ("fee", .string(fee)), ("feeRounds", int(Int(feeRounds))),
            ("feeChains", .array(feeChains.map { .object([("chain", int($0.chain)), ("pays", .string($0.pays))]) })),
            ("dustHeight", int(dustHeight)), ("dustTime", int(dustTime)), ("goodUntil", int(goodUntil)), ("ttl", int(ttl)),
        ])
    }
}
