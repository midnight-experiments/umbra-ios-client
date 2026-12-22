// The proving material on the device: the 12 public files a shielded transfer with its Dust fee needs (the Zswap spend
// and output circuits, the Dust spend circuit, the parameters for 2^13 to 2^15 rows; 29.9 MB), which the Rust library
// lists with the SHA-256 the ledger expects for each (`provingMaterialFiles`). They are downloaded once from their
// source (by default Midnight's data provider, `https://srs.midnight.network/`, the address the wallet SDK's prover and
// the proof server fetch them from), each checked against its hash, and kept in the app's Application Support folder,
// excluded from device backups, so a later launch downloads nothing.
//
// - **A download** fetches each file not held from `<source>/<name>`, writes it under a temporary name beside its
//   place (`<name>.<UUID>.download`, one per download), checks the answer's status, the file's size and its SHA-256,
//   and only then moves it into place and records where it came from (`origins.json`: the address, the size, the hash,
//   when). A file missing at the source, cut short, of another size or with another hash is not kept, and the error
//   names it. The files already held stay.
// - **Before use** (`material()`), every file is read and its SHA-256 checked again; the Rust library's
//   `ProvingMaterial` checks each against the ledger's hash once more. A file that is missing or fails names itself,
//   and a file whose hash fails is deleted, so the next download fetches it again. Nothing is proved without all 12.
//
// Nothing here is secret: the files are public, the same for every wallet. No wallet data is sent with a request.

import CryptoKit
import Foundation
import PsClient

/// One file of the proving material, as the store holds it.
public struct MaterialFileState: Equatable, Sendable {
    /// The data provider's name of the file (`zswap/10/spend.prover`, `bls_midnight_2p15`, …).
    public let name: String
    public let size: UInt64
    /// The SHA-256 the ledger expects, hex.
    public let sha256: String
    public let what: String
    /// Whether the file is in place with its size and a record of where it came from. Its hash is checked at each use.
    public let held: Bool
    /// The address it was downloaded from, when it is held.
    public let origin: String?
}

/// Where a held file came from, kept beside the files in `origins.json`.
struct MaterialOrigin: Codable, Equatable {
    var url: String
    var size: UInt64
    var sha256: String
    /// ISO 8601, UTC.
    var downloadedAt: String
}

/// The proving material on the device (see the file's description).
public final class MaterialStore: @unchecked Sendable {
    /// Midnight's data provider, where the wallet SDK's prover and the proof server fetch the material.
    public static let defaultSource = "https://srs.midnight.network/"

    public let folder: URL
    /// The files the material is made of, from the Rust library.
    public let files: [ExpectedMaterialFile]
    private let session: URLSession
    private let lock = NSLock()
    private let fileManager = FileManager.default

    /// The store in `folder` (made if needed and excluded from backups), for `files` (the Rust library's list by
    /// default), downloading through `session`.
    public init(folder: URL, files: [ExpectedMaterialFile] = provingMaterialFiles(), session: URLSession = .shared) throws {
        self.folder = folder
        self.files = files
        self.session = session
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// The store in the app's Application Support folder, `ProvingMaterial/`.
    public static func applicationSupport(session: URLSession = .shared) throws -> MaterialStore {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try MaterialStore(folder: base.appendingPathComponent("ProvingMaterial", isDirectory: true), session: session)
    }

    /// The total size of the material, in bytes.
    public var totalSize: UInt64 { files.reduce(0) { $0 + $1.size } }

    /// Each file, held or not. Reads sizes and the records only; the hashes are checked at each use.
    public func states() -> [MaterialFileState] {
        let origins = lock.withLock { readOrigins() }
        return files.map { f in
            let origin = origins[f.name]
            let held = origin?.sha256 == f.sha256 && fileSize(path(f.name)) == f.size
            return MaterialFileState(name: f.name, size: f.size, sha256: f.sha256, what: f.what, held: held, origin: held ? origin?.url : nil)
        }
    }

    /// Whether every file is held.
    public var complete: Bool { states().allSatisfy(\.held) }

    /// Downloads every file not held from `source` (its address ends with or without `/`), one at a time, checking each.
    /// `progress` is told the bytes received of those to download, and their total. Returns the names downloaded (none
    /// when every file was held). Throws at the first file that fails, naming it; those downloaded before it stay.
    @discardableResult
    public func download(from source: String, progress: @escaping @Sendable (_ received: UInt64, _ total: UInt64) -> Void = { _, _ in })
        async throws -> [String] {
        let base = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let root = URL(string: base.hasSuffix("/") ? base : base + "/"), let scheme = root.scheme, ["http", "https"].contains(scheme),
              root.host != nil else {
            throw WalletError("the proving material's source is not an http or https address: \(base)")
        }
        let wanted = states().filter { !$0.held }
        let total = wanted.reduce(UInt64(0)) { $0 + $1.size }
        var done: UInt64 = 0
        progress(0, total)
        for file in wanted {
            guard let url = URL(string: file.name, relativeTo: root)?.absoluteURL else { throw WalletError("\(file.name): no address under \(base)") }
            let before = done
            try await fetch(file, from: url) { received in progress(before + min(received, file.size), total) }
            done += file.size
            progress(done, total)
        }
        return wanted.map(\.name)
    }

    /// The material for the prover: every file read and checked against its hash, then handed to the Rust library's
    /// `ProvingMaterial`, which checks each again. A file missing, of another size or with another hash names itself; one
    /// with another hash is deleted with its record.
    public func material() throws -> ProvingMaterial {
        var given: [MaterialFile] = []
        for f in files {
            let url = path(f.name)
            guard let bytes = fileManager.contents(atPath: url.path) else {
                throw WalletError("the proving material lacks \(f.name): download it first")
            }
            if UInt64(bytes.count) != f.size || hex(SHA256.hash(data: bytes)) != f.sha256 {
                lock.withLock {
                    try? fileManager.removeItem(at: url)
                    var origins = readOrigins()
                    origins[f.name] = nil
                    writeOrigins(origins)
                }
                throw WalletError("\(f.name) on this device is not the file the ledger expects (its SHA-256 differs): it was deleted, download it again")
            }
            given.append(MaterialFile(name: f.name, bytes: bytes))
        }
        return try ProvingMaterial(files: given)
    }

    /// Deletes every file and record of the material.
    public func remove() throws {
        try lock.withLock {
            for item in try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                try fileManager.removeItem(at: item)
            }
        }
    }

    // MARK: - one file

    /// Downloads `file` from `url` under a temporary name beside its place, checks it, and moves it into place.
    private func fetch(_ file: MaterialFileState, from url: URL, received: @escaping @Sendable (UInt64) -> Void) async throws {
        let target = path(file.name)
        // A name of its own: two downloads of one file do not share it (spec 00105, C4).
        let temporary = target.appendingPathExtension("\(UUID().uuidString).download")
        try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporary) }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let status: Int = try await withCheckedThrowingContinuation { continuation in
            var observation: NSKeyValueObservation?
            let task = session.downloadTask(with: request) { location, response, error in
                observation?.invalidate()
                if let error {
                    let code = (error as? URLError)?.code.rawValue ?? 0
                    continuation.resume(throwing: WalletError("the download of \(file.name) failed or was cut short (\(code)): nothing of it was kept"))
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if let location, status == 200 {
                    // The system deletes its own file when this returns: it moves to the temporary name first.
                    do {
                        try FileManager.default.moveItem(at: location, to: temporary)
                    } catch {
                        continuation.resume(throwing: WalletError("\(file.name) could not be written on this device"))
                        return
                    }
                }
                continuation.resume(returning: status)
            }
            observation = task.observe(\.countOfBytesReceived) { task, _ in received(UInt64(max(0, task.countOfBytesReceived))) }
            task.resume()
        }
        if status == 404 { throw WalletError("the source has no \(file.name) (HTTP 404): nothing of it was kept") }
        if status != 200 { throw WalletError("the source answered HTTP \(status) for \(file.name): nothing of it was kept") }
        let size = fileSize(temporary) ?? 0
        if size != file.size {
            throw WalletError("\(file.name) came as \(size) bytes, not the \(file.size) the ledger's file has: it was cut short or is another file; nothing of it was kept")
        }
        guard try sha256(of: temporary) == file.sha256 else {
            throw WalletError("\(file.name) is not the file the ledger expects (its SHA-256 differs): nothing of it was kept")
        }
        try lock.withLock {
            try? fileManager.removeItem(at: target)
            try fileManager.moveItem(at: temporary, to: target)
            var origins = readOrigins()
            origins[file.name] = MaterialOrigin(url: url.absoluteString, size: file.size, sha256: file.sha256, downloadedAt: isoNow())
            writeOrigins(origins)
        }
    }

    // MARK: - files

    private func path(_ name: String) -> URL {
        name.split(separator: "/").reduce(folder) { $0.appendingPathComponent(String($1)) }
    }

    private var originsURL: URL { folder.appendingPathComponent("origins.json") }

    private func readOrigins() -> [String: MaterialOrigin] {
        guard let data = fileManager.contents(atPath: originsURL.path) else { return [:] }
        return (try? JSONDecoder().decode([String: MaterialOrigin].self, from: data)) ?? [:]
    }

    private func writeOrigins(_ origins: [String: MaterialOrigin]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(origins) { try? data.write(to: originsURL, options: .atomic) }
    }

    private func fileSize(_ url: URL) -> UInt64? {
        (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value
    }

    /// The SHA-256 of a file, read a mebibyte at a time.
    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hex(hasher.finalize())
    }

    private func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func isoNow() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }
}
