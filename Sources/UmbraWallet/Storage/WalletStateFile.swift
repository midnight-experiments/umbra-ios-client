// A wallet's state on one server as one property list, `<prefix>/wallet.plist`: what the syncs found (the shielded half
// now, the Dust half from phase 4 of the plan), never a secret. The public files and the masks are files of their own
// beside it (`Sync/Shielded.swift`). The property list is written last at a save, so a save cut short leaves the last
// whole state.

import Foundation

/// What a wallet keeps of each half.
public struct WalletRecord: Codable, Sendable {
    public var shielded: ShieldedStored?
}

/// The property list of one wallet on one server.
public final class WalletStateFile {
    public let storage: Storage
    public let key: String
    public private(set) var record: WalletRecord

    public init(storage: Storage, key: String) throws {
        self.storage = storage
        self.key = key
        if let data = try storage.read(key) {
            record = try PropertyListDecoder().decode(WalletRecord.self, from: data)
        } else {
            record = WalletRecord()
        }
    }

    /// Changes the record and writes it.
    public func update(_ change: (inout WalletRecord) -> Void) throws {
        var next = record
        change(&next)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try storage.write(key, try encoder.encode(next))
        record = next
    }

    /// Removes the property list.
    public func delete() throws {
        try storage.delete(key)
        record = WalletRecord()
    }
}
