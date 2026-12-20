// A wallet's state on one server as one property list, `<prefix>/wallet.plist`: what the syncs found (the shielded half,
// the Dust half, and the unshielded outputs of a wallet that reads them), never a secret. The public files and the masks are files of their own beside it
// (`Sync/Shielded.swift`, `Sync/Dust.swift`). The property list is written last at a save, so a save cut short leaves
// the last whole state. The two halves sync at the same time and each saves its part: a change is made under a lock, so
// neither half's write loses the other's.

import Foundation

/// What a wallet keeps of each half.
public struct WalletRecord: Codable, Sendable {
    public var shielded: ShieldedStored?
    public var dust: DustStored?
    /// The unshielded outputs (`Sync/Unshielded.swift`); absent in a record written before the wallet read them, and
    /// for a wallet that does not.
    public var unshielded: UnshieldedStored?
}

/// The property list of one wallet on one server.
public final class WalletStateFile: @unchecked Sendable {
    public let storage: Storage
    public let key: String
    private let lock = NSLock()
    private var held: WalletRecord
    public var record: WalletRecord { lock.withLock { held } }

    public init(storage: Storage, key: String) throws {
        self.storage = storage
        self.key = key
        if let data = try storage.read(key) {
            held = try PropertyListDecoder().decode(WalletRecord.self, from: data)
        } else {
            held = WalletRecord()
        }
    }

    /// Changes the record and writes it.
    public func update(_ change: (inout WalletRecord) -> Void) throws {
        try lock.withLock {
            var next = held
            change(&next)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try storage.write(key, try encoder.encode(next))
            held = next
        }
    }

    /// Removes the property list.
    public func delete() throws {
        try lock.withLock {
            try storage.delete(key)
            held = WalletRecord()
        }
    }

    /// Puts back the record held in memory, after a sync that failed (storage is put back by `SyncJournal`).
    func restore(_ previous: WalletRecord) {
        lock.withLock { held = previous }
    }
}
