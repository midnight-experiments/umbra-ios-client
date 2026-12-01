// The Rust library's Dust functions the wallet calls (`dustFirstNonce`, `dustCommitment`, `dustNullifier`,
// `successorDustUtxo`, `updatedValue`, `dustGenerationValue`), under names of their own, and the bindings' Dust records
// under names that UmbraClient does not use: this file imports the bindings alone, because UmbraClient has a
// `DustParameters` of its own (the manifest's, as decimal strings). Field elements are 32 bytes little-endian, values
// in specks or stars decimal strings, times seconds since 1970 (the ledger package keeps whole seconds of a `Date`,
// its milliseconds dropped).

import Foundation
import PsClient

/// The bindings' Dust parameters, as the ledger takes them.
public typealias LedgerDustParameters = DustParameters
/// The bindings' Dust output with its tree position: the ledger's `QualifiedDustOutput`.
public typealias LedgerDustOutput = QualifiedDustOutput
/// The bindings' generation record of a Night output: the ledger's `DustGenerationInfo`.
public typealias LedgerGenerationInfo = DustGenerationInfo

enum RustDust {
    /// The nonce of the first Dust coin of a Night output for `owner`, 32 bytes little-endian.
    static func firstNonce(backingNight: [UInt8], owner: [UInt8]) throws -> [UInt8] {
        [UInt8](try firstNonceOf(Data(backingNight), Data(owner)))
    }

    /// A Dust output's commitment, 32 bytes little-endian.
    static func commitment(_ output: LedgerDustOutput) throws -> [UInt8] {
        [UInt8](try commitmentOf(output))
    }

    /// The nullifier a spend of the output publishes, with the wallet's Dust secret key; 32 bytes little-endian.
    static func nullifier(_ output: LedgerDustOutput, _ keys: WalletKeys) throws -> [UInt8] {
        [UInt8](try nullifierOf(output, keys))
    }

    /// The output a spend of `output` makes: declared at `now` (seconds), paying `fee` specks, its commitment at
    /// `position` of the tree.
    static func successor(_ output: LedgerDustOutput, now: UInt64, fee: String, position: UInt64, generation: LedgerGenerationInfo,
                          keys: WalletKeys, parameters: LedgerDustParameters) throws -> LedgerDustOutput {
        try successorOf(output, now, fee, position, generation, keys, parameters)
    }

    /// What an output made at `ctime` with `initialValue` specks is worth at `now` (seconds), in specks.
    static func updatedValue(ctime: UInt64, initialValue: String, generation: LedgerGenerationInfo, now: UInt64,
                             parameters: LedgerDustParameters) throws -> String {
        try valueOf(ctime, initialValue, generation, now, parameters)
    }

    /// What the generation tree's position of a Night output stores, 32 bytes.
    static func generationValue(_ generation: LedgerGenerationInfo) throws -> [UInt8] {
        [UInt8](try generationOf(generation))
    }
}

// The bindings' free functions, reached from file scope, where none of their names is declared.
private func firstNonceOf(_ night: Data, _ owner: Data) throws -> Data { try dustFirstNonce(backingNight: night, owner: owner) }
private func commitmentOf(_ output: LedgerDustOutput) throws -> Data { try dustCommitment(output: output) }
private func nullifierOf(_ output: LedgerDustOutput, _ keys: WalletKeys) throws -> Data { try dustNullifier(output: output, keys: keys) }
private func successorOf(_ output: LedgerDustOutput, _ now: UInt64, _ fee: String, _ position: UInt64, _ generation: LedgerGenerationInfo,
                         _ keys: WalletKeys, _ parameters: LedgerDustParameters) throws -> LedgerDustOutput {
    try successorDustUtxo(output: output, now: now, subtractFee: fee, newCommitmentIndex: position, generationInfo: generation, keys: keys,
                          dustParameters: parameters)
}
private func valueOf(_ ctime: UInt64, _ initialValue: String, _ generation: LedgerGenerationInfo, _ now: UInt64,
                     _ parameters: LedgerDustParameters) throws -> String {
    try updatedValue(ctime: ctime, initialValue: initialValue, generationInfo: generation, now: now, dustParameters: parameters)
}
private func generationOf(_ generation: LedgerGenerationInfo) throws -> Data { try dustGenerationValue(generationInfo: generation) }
