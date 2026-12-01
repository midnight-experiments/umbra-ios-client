// A store in front of the wallet's store that, while a sync runs, remembers what each key held before the sync first
// wrote or deleted it, so a sync that fails puts storage back byte for byte. The shielded half saves before the Dust
// half syncs: a Dust sync that fails after it must still leave both halves as they were, in storage as in memory.
// Outside a sync it only passes every call through.

import Foundation

public final class SyncJournal: Storage {
    public let base: Storage
    private let lock = NSLock()
    /// While recording: the bytes each key held before the sync's first write or delete of it.
    private var held: [String: Data]?
    /// While recording: the keys that held nothing before the sync wrote them.
    private var absent: Set<String> = []

    public init(base: Storage) {
        self.base = base
    }

    /// Starts recording.
    func begin() {
        lock.withLock {
            held = [:]
            absent = []
        }
    }

    /// Keeps what the sync wrote, and stops recording.
    func commit() {
        lock.withLock {
            held = nil
            absent = []
        }
    }

    /// Puts back every key the sync wrote or deleted, and stops recording.
    func rollback() throws {
        let (values, missing) = lock.withLock { () -> ([String: Data], Set<String>) in
            defer {
                held = nil
                absent = []
            }
            return (held ?? [:], absent)
        }
        for key in missing.sorted() { try base.delete(key) }
        for key in values.keys.sorted() { try base.write(key, values[key]!) }
    }

    private func remember(_ key: String) throws {
        let recording = lock.withLock { held != nil && held![key] == nil && !absent.contains(key) }
        guard recording else { return }
        let previous = try base.read(key)
        lock.withLock {
            if let previous { held?[key] = previous } else { absent.insert(key) }
        }
    }

    public func read(_ key: String) throws -> Data? { try base.read(key) }

    public func write(_ key: String, _ value: Data) throws {
        try remember(key)
        try base.write(key, value)
    }

    public func delete(_ key: String) throws {
        try remember(key)
        try base.delete(key)
    }

    public func keys(prefix: String) throws -> [String] { try base.keys(prefix: prefix) }
}
