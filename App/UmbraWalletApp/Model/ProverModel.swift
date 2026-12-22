// What Details' Prover section shows and what its buttons do: the proving material on this device (`MaterialStore`:
// which of its 12 files are held, a download from the source Config names, its progress and outcome), the number of
// threads a proof takes (a setting kept in the app's user defaults, by default the processor count, at most 8), and the
// prover's requests (`Prover`) with their states, times, threads and memory.
//
// "Prove the test transactions" proves the two synthetic transactions bundled with the wallet's package (made-up keys,
// public: `TestTransactions.swift`), one after the other. Since they are public, each proved result is written to the
// app's Documents folder (`prover-tests/<kind>-<time>.proved.bin`, with a line of its figures in `proofs.jsonl`), where a
// verifier outside the app reads it (`scripts/app-proofs.sh fetch`). A transfer is proved through the same prover
// (`proveTransfer`, the Send sheet's), one request at a time with the others; its transaction is never written
// anywhere, proved or not.
//
// The last proof made on this device (its time, its number of proofs, its threads) is kept in the user defaults: the
// Send sheet's review estimates a transfer's proofs from it, and says when there is none.
//
// The prover proves with the Rust library's `prove` and the material, read and checked from the store at the first
// proof and kept until the material is downloaded again or deleted. In Debug builds the UI tests' `-UmbraUITestReset`
// deletes the material, the thread setting and the last proof too, and `-UmbraUITestProverRoom <MiB>` makes the room iOS
// reports for the app that many MiB (a simulator reports none), so the refusal for too little memory can be seen.

import Foundation
import PsClient
import SwiftUI
import UmbraWallet

/// A proof made on this device: what the Send sheet's estimate is made from.
struct MeasuredProof: Codable, Equatable {
    let seconds: Double
    let proofs: Int
    let threads: Int
    let label: String
}

/// The material as the prover takes it, read from the store once and kept: reached from the prover's thread.
final class MaterialCache: @unchecked Sendable {
    private let lock = NSLock()
    private var material: ProvingMaterial?
    private let store: MaterialStore?

    init(_ store: MaterialStore?) { self.store = store }

    func get() throws -> ProvingMaterial {
        try lock.withLock {
            if let material { return material }
            guard let store else { throw WalletError("the app has no folder for the proving material") }
            let read = try store.material()
            material = read
            return read
        }
    }

    func drop() { lock.withLock { material = nil } }
}

@MainActor
final class ProverModel: ObservableObject {
    /// The material's files, held or not.
    @Published private(set) var files: [MaterialFileState] = []
    @Published private(set) var downloading = false
    /// Bytes received of those being downloaded, and their total.
    @Published private(set) var received: UInt64 = 0
    @Published private(set) var total: UInt64 = 0
    /// The last download's outcome, in words, and whether it failed.
    @Published private(set) var downloadNote = ""
    @Published private(set) var downloadFailed = false
    /// The threads a proof takes; kept (`setThreads`).
    @Published private(set) var threads: Int
    /// The requests made since launch, in the order made.
    @Published private(set) var requests: [ProvingRequest] = []
    /// The last proof made on this device, kept over launches.
    @Published private(set) var lastProof: MeasuredProof?

    private static let threadsKey = "umbra-prover-threads"
    private static let lastProofKey = "umbra-prover-last-proof"
    /// The proofs each request takes, by its identifier.
    private var proofCounts: [UUID: Int] = [:]
    private let store: MaterialStore?
    private let cache: MaterialCache
    private var prover: Prover!
    /// The test transaction each test request proves, by its identifier.
    private var testKinds: [UUID: String] = [:]

    init() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UmbraUITestReset") {
            UserDefaults.standard.removeObject(forKey: Self.threadsKey)
            UserDefaults.standard.removeObject(forKey: Self.lastProofKey)
            try? MaterialStore.applicationSupport().remove()
        }
        var system = ProverSystem.current
        if let i = arguments.firstIndex(of: "-UmbraUITestProverRoom"), i + 1 < arguments.count, let mebibytes = UInt64(arguments[i + 1]) {
            system.availableMemory = { mebibytes << 20 }
        }
        #else
        let system = ProverSystem.current
        #endif
        lastProof = UserDefaults.standard.data(forKey: Self.lastProofKey).flatMap { try? JSONDecoder().decode(MeasuredProof.self, from: $0) }
        let kept = UserDefaults.standard.integer(forKey: Self.threadsKey)
        threads = kept > 0 ? min(kept, Prover.maxThreads) : Prover.defaultThreads
        store = try? MaterialStore.applicationSupport()
        let cache = MaterialCache(store)
        self.cache = cache
        prover = Prover(prove: { unproven, threads in try prove(unproven: unproven, material: cache.get(), threads: threads) }, system: system,
                        onChange: { [weak self] r in Task { @MainActor in self?.changed(r.id) } })
        files = store?.states() ?? []
    }

    /// Sets the threads a proof takes (1 to `Prover.maxThreads`), and keeps the setting.
    func setThreads(_ n: Int) {
        threads = max(1, min(n, Prover.maxThreads))
        UserDefaults.standard.set(threads, forKey: Self.threadsKey)
    }

    // MARK: - the material

    var heldCount: Int { files.filter(\.held).count }
    var complete: Bool { !files.isEmpty && files.allSatisfy(\.held) }
    var totalSize: UInt64 { files.reduce(0) { $0 + $1.size } }

    /// Downloads the files not held from `source`, each checked; the outcome in `downloadNote`.
    func download(from source: String) async {
        guard let store, !downloading else { return }
        downloading = true
        downloadFailed = false
        downloadNote = ""
        received = 0
        total = 0
        let started = Date()
        let report: @Sendable (UInt64, UInt64) -> Void = { [weak self] received, total in
            Task { @MainActor in
                guard let self, self.downloading else { return }
                self.received = max(self.received, received)
                self.total = total
            }
        }
        do {
            let names = try await store.download(from: source, progress: report)
            let seconds = Date().timeIntervalSince(started)
            downloadNote = names.isEmpty ? "Every file was held: nothing was downloaded."
                : "Downloaded \(plural(names.count, "file")) (\(bytes(Int(names.compactMap { n in files.first { $0.name == n }?.size }.reduce(0, +))))) "
                + "in \(ms(seconds * 1000)), each checked against the hash the ledger expects."
        } catch {
            downloadFailed = true
            downloadNote = "The download stopped: \(Prover.reason(error))."
        }
        cache.drop()
        files = store.states()
        downloading = false
    }

    /// Deletes the material; a proof needs it downloaded again.
    func deleteMaterial() {
        guard let store, !downloading else { return }
        do {
            try store.remove()
            downloadFailed = false
            downloadNote = "The proving material was deleted from this device."
        } catch {
            downloadFailed = true
            downloadNote = "The material could not be deleted: \(error.localizedDescription)"
        }
        cache.drop()
        files = store.states()
    }

    /// The host the held files came from.
    var origin: String? {
        files.compactMap(\.origin).first.flatMap { URL(string: $0) }.map { u in "\(u.scheme ?? "")://\(u.host ?? "")\(u.port.map { ":\($0)" } ?? "")" }
    }

    // MARK: - the requests

    /// Whether a request is waiting or proving.
    var busy: Bool { requests.contains { !$0.state.ended } }

    /// The two test transactions, one after the other, with the threads set.
    func proveTestTransactions() {
        for (kind, label) in TestTransaction.kinds {
            do {
                let transaction = try TestTransaction(kind)
                let r = prover.submit(transaction, label: label, threads: threads)
                testKinds[r.id] = kind
                proofCounts[r.id] = kind == "zswap-transfer" ? 3 : 1
                show(r)
            } catch {
                downloadNote = Prover.reason(error)
            }
        }
    }

    func cancel(_ id: UUID) {
        prover.cancel(id)
        if let r = prover.request(id) { show(r) }
    }

    /// Logout: every request forgotten, here and in the prover, with what they proved; one proving is dropped when it
    /// ends, and its end adds nothing here (`changed` finds no request).
    func forget() {
        prover.forget()
        requests = []
        proofCounts = [:]
        testKinds = [:]
    }

    /// A transfer's unproved transaction, proved with the threads set, after the requests made before it. The prover
    /// clears it when the request ends; the result is the request's (`ended`), never written anywhere.
    func proveTransfer(_ transfer: UnprovedTransaction, label: String, proofs: Int) -> UUID {
        let r = prover.submit(transfer, label: label, threads: threads)
        proofCounts[r.id] = proofs
        show(r)
        return r.id
    }

    /// A dApp's request (spec 00099, Part 4), proved with the threads set after the requests made before it: the fee
    /// intent of a dApp's transaction, proved without sealing (`proveUnsealed`, with the wallet's material), or one of the
    /// dApp's circuits (`prove` given, which holds its material; `hash` gives no hash for a proof that is no transaction).
    /// `proofs` counts toward the time a transfer's proofs are estimated at only for a fee intent.
    func proveForDapp(_ unproved: UnprovedTransaction, label: String, prove own: Prover.ProveFunction? = nil, hash: Prover.HashFunction? = nil,
                      neededMemory: UInt64? = nil, proofs: Int?) -> UUID {
        let cache = cache
        let proveUnsealedFee: Prover.ProveFunction = { unproven, threads in try proveUnsealed(unproven: unproven, material: cache.get(), threads: threads) }
        let r = prover.submit(unproved, label: label, threads: threads, prove: own ?? proveUnsealedFee, hash: hash ?? { _ in "" },
                              neededMemory: neededMemory)
        if let proofs { proofCounts[r.id] = proofs }
        show(r)
        return r.id
    }

    /// The wallet's own proving material, read and checked (the files must be held).
    func walletMaterial() throws -> ProvingMaterial {
        try cache.get()
    }

    /// Waits until a request ends; nil for one this prover never made.
    func ended(_ id: UUID) async -> ProvingRequest? {
        await prover.ended(id)
    }

    /// The time the proofs of a transfer of `proofs` proofs would take on this device, from the last proof made here:
    /// nil when none was made.
    func estimate(proofs: Int) -> (seconds: Double, from: MeasuredProof)? {
        guard let last = lastProof, last.proofs > 0 else { return nil }
        return (last.seconds / Double(last.proofs) * Double(proofs), last)
    }

    /// A request changed: the screens take it as the prover holds it now (the latest of the changes told).
    private func changed(_ id: UUID) {
        guard let r = prover.request(id) else { return }
        let ended = requests.first { $0.id == id }.map { !$0.state.ended && r.state.ended } ?? r.state.ended
        show(r)
        if ended, r.state == .done, let kind = testKinds[id] { keep(r, kind: kind) }
        if ended, r.state == .done, let seconds = r.seconds, let proofs = proofCounts[id] {
            let measured = MeasuredProof(seconds: seconds, proofs: proofs, threads: r.threads, label: r.label)
            lastProof = measured
            if let data = try? JSONEncoder().encode(measured) { UserDefaults.standard.set(data, forKey: Self.lastProofKey) }
        }
    }

    private func show(_ r: ProvingRequest) {
        if let i = requests.firstIndex(where: { $0.id == r.id }) { requests[i] = r } else { requests.append(r) }
    }

    /// A test transaction's proved bytes and figures, in Documents for a verifier outside the app. Test transactions
    /// only: they are public.
    private func keep(_ r: ProvingRequest, kind: String) {
        guard let proved = r.proved,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = documents.appendingPathComponent("prover-tests", isDirectory: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let name = "\(kind)-\(stamp)-\(r.id.uuidString.prefix(8)).proved.bin"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try proved.write(to: folder.appendingPathComponent(name), options: .atomic)
            let line: [String: Any] = [
                "file": name, "kind": kind, "label": r.label, "threads": r.threads, "seconds": r.seconds ?? 0,
                "peakFootprint": r.peakFootprint ?? 0, "footprintBefore": r.footprintBefore ?? 0,
                "availableMemory": r.availableMemory ?? 0, "bytes": proved.count, "hash": r.hash ?? "",
                "at": ISO8601DateFormatter().string(from: Date()),
            ]
            var data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
            data.append(0x0A)
            let log = folder.appendingPathComponent("proofs.jsonl")
            if let handle = try? FileHandle(forWritingTo: log) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: log)
            }
        } catch {
            // Writing the public result is a convenience for a verifier; the proof itself stands.
        }
    }
}
