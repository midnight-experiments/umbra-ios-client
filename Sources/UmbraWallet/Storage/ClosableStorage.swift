// A store in front of a wallet's store that can be closed for good: from `close()` on, every read, write and delete is
// refused, and `close()` returns only once no call that started before it is still under way. The app's Logout closes
// the store of the wallet it logs out of before it deletes that wallet's files, so a sync or an update that is still
// stopping (its requests cancelled, its scan ending its piece, a half going back to what it held) cannot write a file of
// the wallet again after the deletion.

import Foundation

/// Why a call to a closed store was refused.
public struct StorageClosed: Error, CustomStringConvertible, Sendable {
    public init() {}
    public var description: String { "the wallet's storage is closed" }
}

public final class ClosableStorage: Storage, @unchecked Sendable {
    public let base: Storage
    private let condition = NSCondition()
    private var closed = false
    /// Calls under way.
    private var active = 0

    public init(base: Storage) {
        self.base = base
    }

    public var isClosed: Bool {
        condition.lock()
        defer { condition.unlock() }
        return closed
    }

    /// Refuses every call from now on, and waits for the calls under way to end (a file's write, milliseconds).
    public func close() {
        condition.lock()
        closed = true
        while active > 0 { condition.wait() }
        condition.unlock()
    }

    private func pass<T>(_ body: () throws -> T) throws -> T {
        condition.lock()
        if closed {
            condition.unlock()
            throw StorageClosed()
        }
        active += 1
        condition.unlock()
        defer {
            condition.lock()
            active -= 1
            if active == 0 { condition.broadcast() }
            condition.unlock()
        }
        return try body()
    }

    public func read(_ key: String) throws -> Data? { try pass { try base.read(key) } }

    public func write(_ key: String, _ value: Data) throws { try pass { try base.write(key, value) } }

    public func delete(_ key: String) throws { try pass { try base.delete(key) } }

    public func keys(prefix: String) throws -> [String] { try pass { try base.keys(prefix: prefix) } }
}
