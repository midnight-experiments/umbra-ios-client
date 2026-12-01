// The two synthetic test transactions Details' Prover section proves ("Prove the test transactions"), so the prover can
// be tried and timed on a device with no wallet and no coin: a Zswap transfer (one coin spent, a payment and the change:
// three proofs) and a Dust spend that pays its own fee (one proof). They are project 00068's phase 1 baseline
// (`baseline/transactions/`, made by `make-transactions.mjs` with `@midnightntwrk/ledger-v9` 1.0.2 from made-up keys
// and fixed seeds), the same bytes as the Rust library's `mobile/tests/prove/`:
//
//   zswap-transfer.unproven.bin   2,204 bytes   SHA-256 48c40b14c1246c36e58b805b7d6ba452bd38b9ade75ce9440ad1d6b054ee1f39
//   dust-spend.unproven.bin       1,393 bytes   SHA-256 116d1d73768b1b77645531469ea51d516cbbfd48e99bcca6175e779706ea7d92
//
// **They are public**: no wallet's key is in them, so unlike a transfer's they may be kept, and the proved result of
// each may be written to a file for a verifier outside the app (the app writes it to its Documents folder). A proved
// test transaction is valid only against its own synthetic ledger state, which no network holds: it cannot be
// submitted anywhere.

import Foundation

/// One of the synthetic test transactions (see the file's description).
public final class TestTransaction: UnprovedTransaction {
    /// The file's name without its extension: `zswap-transfer` or `dust-spend`.
    public let kind: String
    /// What it is, in words.
    public let label: String
    private var bytes: Data
    private let lock = NSLock()

    public static let kinds: [(kind: String, label: String)] = [
        ("zswap-transfer", "the test Zswap transfer (3 proofs)"),
        ("dust-spend", "the test Dust spend (1 proof)"),
    ]

    /// The test transaction `kind`, read from the package's resources.
    public init(_ kind: String) throws {
        guard let label = Self.kinds.first(where: { $0.kind == kind })?.label,
              let url = Bundle.module.url(forResource: kind, withExtension: "unproven.bin", subdirectory: "TestTransactions"),
              let bytes = try? Data(contentsOf: url) else {
            throw WalletError("no test transaction \(kind)")
        }
        self.kind = kind
        self.label = label
        self.bytes = bytes
    }

    public func withTransaction<T>(_ body: (Data) throws -> T) throws -> T {
        try lock.withLock {
            if bytes.isEmpty { throw WalletError("the test transaction was cleared") }
            return try body(bytes)
        }
    }

    public func clear() {
        lock.withLock { bytes = Data() }
    }
}
