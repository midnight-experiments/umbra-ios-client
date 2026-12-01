// Where a wallet keeps what it synced, between sessions: a flat store of named byte values. On the device the values are
// files under one folder in Application Support, excluded from device backups (`FileStorage`); tests and the command
// line's default run use a store in memory (`MemoryStorage`). Ported from the web wallet's `src/storage/`.
//
// Nothing secret is stored: no mnemonic, seed or secret key. What is stored is the public files (as files), the masks,
// and the wallet's state (what the sync found: coins, records, positions), one property list a wallet, under a prefix
// made from the wallet identifier (a digest of its public keys) and the server.

import Foundation

/// A flat store of named values. A key is a path of names joined by `/`, none empty, `.` or `..`.
public protocol Storage: AnyObject {
    func read(_ key: String) throws -> Data?
    func write(_ key: String, _ value: Data) throws
    func delete(_ key: String) throws
    /// Every key that starts with `prefix`, sorted.
    func keys(prefix: String) throws -> [String]
}

/// Refuses a key with an empty part, `.` or `..`.
func checkStorageKey(_ key: String) throws {
    let parts = key.split(separator: "/", omittingEmptySubsequences: false)
    if parts.isEmpty || parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) { throw WalletError("not a storage key: \(key)") }
}

/// A store in memory: tests, and a command-line run that keeps nothing.
public final class MemoryStorage: Storage {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    public init() {}

    public func read(_ key: String) throws -> Data? { lock.withLock { values[key] } }

    public func write(_ key: String, _ value: Data) throws {
        try checkStorageKey(key)
        lock.withLock { values[key] = value }
    }

    public func delete(_ key: String) throws { lock.withLock { _ = values.removeValue(forKey: key) } }

    public func keys(prefix: String) throws -> [String] { lock.withLock { values.keys.filter { $0.hasPrefix(prefix) }.sorted() } }
}

/// A store of files under `root`: a key `a/b/c` is the file `<root>/a/b/c`. Each value is written whole, atomically.
/// The root folder is excluded from device backups.
public final class FileStorage: Storage {
    public let root: URL
    private let files = FileManager.default

    public init(root: URL) throws {
        self.root = root
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    /// The store in the app's Application Support folder, `UmbraWallet/`.
    public static func applicationSupport() throws -> FileStorage {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try FileStorage(root: base.appendingPathComponent("UmbraWallet", isDirectory: true))
    }

    private func url(_ key: String) throws -> URL {
        try checkStorageKey(key)
        return key.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    public func read(_ key: String) throws -> Data? {
        let file = try url(key)
        guard files.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    public func write(_ key: String, _ value: Data) throws {
        let file = try url(key)
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try value.write(to: file, options: [.atomic])
    }

    public func delete(_ key: String) throws {
        let file = try url(key)
        if files.fileExists(atPath: file.path) { try files.removeItem(at: file) }
    }

    /// Removes the folder of the keys under `key/`, with whatever it still holds; nothing when there is none.
    public func deleteFolder(_ key: String) throws {
        let folder = try url(key)
        if files.fileExists(atPath: folder.path) { try files.removeItem(at: folder) }
    }

    public func keys(prefix: String) throws -> [String] {
        guard let walker = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        let base = root.standardizedFileURL.path
        var out: [String] = []
        for case let file as URL in walker {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            var path = file.standardizedFileURL.path
            guard path.hasPrefix(base + "/") else { continue }
            path.removeFirst(base.count + 1)
            if path.hasPrefix(prefix) { out.append(path) }
        }
        return out.sorted()
    }
}
