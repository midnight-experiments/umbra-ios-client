// The scan of the commitments file on the GPU through Metal, used as the web wallet uses its WebGPU scan
// (`src/scan/gpu.ts`, `src/platform/browser.ts`): the earlier app's 32-bit-limb kernels (`Metal/PssScanW32.msl`, run by
// `Metal/MetalScanner.swift`) compiled from their source at run time, off the caller's thread; a known scan run on the
// device and its matches compared before the GPU is used; and the CPU scan (`CoreScanner`) whenever the GPU is not
// used: no Metal device, kernels that do not compile, a known scan with other matches, the app not in the foreground
// (iOS refuses GPU work from an app in the background), or a GPU scan that fails (a command buffer refused because the
// app left the foreground in the middle of it, a lost device). A fallback never fails the sync: the scanner's name says
// which scan ran and why the GPU was not used. Whichever scan found a match, the sync confirms it with the CPU kernel,
// one test a match (`Sync/Shielded.swift`).
//
// The secret. The GPU needs the encryption secret key's scalar, which the Rust library otherwise keeps to itself:
// `WalletKeys.gpuScanSecret()` gives a copy for one scan. It is held for that call only, zeroed after it (and
// `MetalScanner` zeroes the digits it makes from it), and never stored, logged or sent. The GPU's buffers, which hold the
// products of the last chunk's points and the secret, are released after each scan.
//
// The kernels are compiled as Metal Shading Language 3.0, the newest an iOS 16 device has (the app's deployment target),
// so no device the app installs on is given a language its Metal lacks.

import Foundation
import Metal
import PsClient
import UmbraClient

/// A known scan, for the check of a GPU scanner before it is used: the commitments file of UmbraDB's fixture chain (15
/// entries, one of zeros), the encryption secret of that chain's wallet A as the scan takes it (a public test value, no
/// real wallet's), and the entries that match. Copied from `scan/webgpu/self-test.ts` of
/// midnight-experiments/universal-gpu-reinspire-client (commit db18c89), which took it from UmbraDB's vectors
/// (`test/private-sync/vectors/commitments-file/fixture-chain.json` and `scan.json`); `MetalScanTests` checks it
/// against the copy of those vectors in this repository.
public struct KnownScan: Sendable {
    public let file: [UInt8]
    public let secret: [UInt8]
    public let matches: [Int]

    public init(file: [UInt8], secret: [UInt8], matches: [Int]) {
        self.file = file
        self.secret = secret
        self.matches = matches
    }

    public static let fixtureChain = KnownScan(
        // Constant hex, checked by the tests: `try!` cannot fail.
        file: try! Bytes.fromHex(
            "7b3dc658713672bde5f25ebeb14f8a7c7c29c90f6a6bb891735d64a0b2cff65733f7bf283e24b7f8f1402ec8c037b8438e200094bb783629d176f9a8"
                + "1795d1d5da79b13e0843371ee19689fb2beb9e30713d3c0ad7af52a377a91eed15e2c4cc75a30803e1c1d55d009d72903599c7fac3b6d10e12e722ff3f"
                + "6868300241d2eeea716ef97ea3ae43ce8d07a2d92e2020f42ece68f8e5e6649c51c8d61c88a4854edd2e071ea4be90214609b44f7ce79c17df79e50000"
                + "0000000000000000000000000000000000000000000000000000000000000000000038fc5252cf8db4eac6f84e7d1995728ce355ac95d9343acf2677"
                + "6e039241901e80053d41201d51bd449821b3adb778c5012b37f3d50d146c5e56530b988c6957fad3da20837c8bc645162edb64dddb2bda575f9ca72516"
                + "6f23463ff63021f290fc8a0e0f0bf53459ad0db2add164fc82005f3e003cf8d7bdd6516a364bb9f04289b8156e18f7cd5c0e303253e27a7893eff5e2d1"
                + "af3d9e8db8a0aae035ff4d967cf523701a654e6dabd81dcdaddecc0fcdb374e3284e103b56d4a8011b1ea21ca86a32f6d5556f9fc5723a103a9eefe5a9"
                + "2a451427ca47300a1843589dee1f70e8b492b14b9b6f3762968108594e2f8120469e61dbdb4258c967f22b20120ec341f7acc39742ac80a216636aa0d2"
                + "6389c1ad52df07a2237f88e0d60c2cdbca7afc5d0f05c1ed5387965196b63c31099d60a9addef81ded8dfd6706e7d1b919d4183264f2"),
        secret: try! Bytes.fromHex("47ac7cd5413691919882b7c33ddb57f7852cbacdfedb76231c51aa191d96f101"),
        matches: [0, 1, 2, 6, 8, 9, 11, 12, 13])
}

/// The scan on the GPU through Metal, with the CPU scan as its fallback. One a process: the app makes it at launch and
/// hands it to every wallet it opens. Its kernels are compiled once (`prepare`), the first time they are needed or when
/// the owner asks, and checked on the known scan.
public final class MetalScan: Scanner, @unchecked Sendable {
    /// What the preparation found: the GPU, the times, or why the GPU is not used.
    public struct Setup: Sendable, Equatable {
        /// The GPU's name.
        public var device: String?
        /// Compiling the kernels' source, building the scanner's pipelines, and running the known scan.
        public var libraryMs: Double?
        public var pipelinesMs: Double?
        public var checkMs: Double?
        /// Why the GPU is not used; nil when it is.
        public var unavailable: String?

        /// One sentence for the screens and the command line.
        public var text: String {
            if let unavailable { return "Metal not used: \(unavailable)." }
            guard let device, let libraryMs, let pipelinesMs, let checkMs else { return "Metal not prepared yet." }
            return "Metal on \(device): kernels compiled in \(String(format: "%.0f", libraryMs + pipelinesMs)) ms (source \(String(format: "%.0f", libraryMs)) ms, "
                + "pipelines \(String(format: "%.0f", pipelinesMs)) ms) at this launch; the known scan passed in \(String(format: "%.1f", checkMs)) ms."
        }
    }

    private enum State {
        case idle
        case preparing(Task<Void, Never>)
        case ready(MetalScanner)
        case unavailable(String)
    }

    /// The scan on the CPU's cores, used whenever the GPU is not.
    public let cpu: CoreScanner
    private let device: MTLDevice?
    private let known: KnownScan
    private let foreground: @Sendable () -> Bool
    private let salt: UInt32?
    private let lock = NSLock()
    private var state: State = .idle
    private var preparation = Setup()
    private var lastName: String

    /// - Parameters:
    ///   - device: the GPU; nil scans on the CPU ("no Metal device").
    ///   - known: the known scan the GPU must pass before it is used.
    ///   - foreground: whether the app is in the foreground, asked before each scan; GPU work is not submitted otherwise.
    ///   - salt: when given, a comparison with it is added to every kernel's bounds test, so the compiler's cache cannot
    ///     hold the source: the time of a first launch (the tests' measurement).
    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), cpu: CoreScanner = CoreScanner(), known: KnownScan = .fixtureChain,
                foreground: @escaping @Sendable () -> Bool = { true }, salt: UInt32? = nil) {
        self.device = device
        self.cpu = cpu
        self.known = known
        self.foreground = foreground
        self.salt = salt
        lastName = device.map { "metal (\($0.name))" } ?? cpu.name
    }

    /// Which scan ran last, and why the GPU was not used when it was not: `metal (Apple M4 Max)`,
    /// `cpu (8 threads), Metal not used: no Metal device`.
    public var name: String { lock.withLock { lastName } }

    public var setup: String? { lock.withLock { preparation.text } }

    /// The preparation's figures (each nil until it ran).
    public var setupFigures: Setup { lock.withLock { preparation } }

    /// Compiles the kernels and runs the known scan, once, on a thread of its own; a call while it runs waits for it.
    /// Nothing is done while the app is not in the foreground: the next call tries again.
    @discardableResult
    public func prepare() async -> Setup {
        let task: Task<Void, Never>? = lock.withLock {
            switch state {
            case .idle:
                let task = Task<Void, Never> {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        DispatchQueue.global(qos: .userInitiated).async {
                            self.runPreparation()
                            done.resume()
                        }
                    }
                }
                state = .preparing(task)
                return task
            case let .preparing(task):
                return task
            case .ready, .unavailable:
                return nil
            }
        }
        await task?.value
        return setupFigures
    }

    private func finish(_ next: State, _ setup: Setup) {
        lock.withLock {
            state = next
            preparation = setup
        }
    }

    private func runPreparation() {
        var setup = Setup()
        guard foreground() else {
            finish(.idle, setup)
            return
        }
        guard let device else {
            setup.unavailable = "no Metal device"
            finish(.unavailable(setup.unavailable!), setup)
            return
        }
        setup.device = device.name
        guard var source = Self.kernelSource() else {
            setup.unavailable = "the kernels' source is not in the app"
            finish(.unavailable(setup.unavailable!), setup)
            return
        }
        if let salt {
            source = source.replacingOccurrences(of: "if (idx >= params.n) { return; }", with: "if (idx >= params.n || params.pad == \(salt)u) { return; }")
        }
        do {
            let options = MTLCompileOptions()
            options.languageVersion = .version3_0
            var started = monotonicMilliseconds()
            let library = try device.makeLibrary(source: source, options: options)
            setup.libraryMs = monotonicMilliseconds() - started
            started = monotonicMilliseconds()
            let scanner = try MetalScanner(device: device, library: library, options: .init(field: .limbs32))
            setup.pipelinesMs = monotonicMilliseconds() - started
            started = monotonicMilliseconds()
            let found = try scanner.scan(entries: Data(known.file), secret: known.secret).positions
            scanner.releaseBuffers()
            setup.checkMs = monotonicMilliseconds() - started
            if found != known.matches {
                setup.unavailable = "the known scan gave other matches (\(found.map(String.init).joined(separator: ", ")) where "
                    + "\(known.matches.map(String.init).joined(separator: ", ")) are known)"
                finish(.unavailable(setup.unavailable!), setup)
                return
            }
            finish(.ready(scanner), setup)
        } catch {
            if !foreground() {
                // Refused because the app left the foreground meanwhile: tried again later.
                finish(.idle, Setup())
                return
            }
            setup.unavailable = "the kernels could not be prepared (\(error))"
            finish(.unavailable(setup.unavailable!), setup)
        }
    }

    /// The kernels' source, as copied (`Metal/PssScanW32.msl`).
    static func kernelSource() -> String? {
        guard let url = Bundle.module.url(forResource: "PssScanW32", withExtension: "msl") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// The GPU scanner once prepared and checked (the tests read its values through it).
    var preparedScanner: MetalScanner? {
        lock.withLock {
            if case let .ready(scanner) = state { return scanner }
            return nil
        }
    }

    /// The prepared GPU scanner, or why there is none.
    private func gpu() async -> Result<MetalScanner, ScanFallback> {
        if !foreground() { return .failure(ScanFallback("the app was not in the foreground")) }
        await prepare()
        return lock.withLock {
            switch state {
            case let .ready(scanner): return .success(scanner)
            case let .unavailable(reason): return .failure(ScanFallback(reason))
            case .idle, .preparing: return .failure(ScanFallback("the app was not in the foreground"))
            }
        }
    }

    public func scan(_ entries: ArraySlice<UInt8>, keys: WalletKeys, progress: (@Sendable (Int, Int) -> Void)?) async throws -> [Int] {
        if entries.count % MetalScanner.entryBytes != 0 {
            throw WalletError("a scan takes whole entries of \(MetalScanner.entryBytes) bytes, got \(entries.count) bytes")
        }
        switch await gpu() {
        case let .failure(fallback):
            let hits = try await cpu.scan(entries, keys: keys, progress: progress)
            setName("\(cpu.name), Metal not used: \(fallback.reason)")
            return hits
        case let .success(scanner):
            do {
                let hits = try await Self.run(scanner, entries, keys: keys)
                let total = entries.count / MetalScanner.entryBytes
                progress?(total, total)
                setName("metal (\(scanner.device.name))")
                return hits
            } catch {
                // A GPU that fails a scan (work refused in the background, a lost device): the same scan on the CPU.
                let hits = try await cpu.scan(entries, keys: keys, progress: progress)
                let left = foreground() ? "" : ", the app having left the foreground"
                setName("\(cpu.name) after Metal failed (\(error)\(left))")
                return hits
            }
        }
    }

    private func setName(_ text: String) {
        lock.withLock { lastName = text }
    }

    /// One GPU scan on a thread of its own (the scanner waits for its command buffers), with the wallet's scalar for this
    /// call only. The entries are read in place.
    static func run(_ scanner: MetalScanner, _ entries: ArraySlice<UInt8>, keys: WalletKeys) async throws -> [Int] {
        if entries.isEmpty { return [] }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Int], Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var secret = [UInt8](repeating: 0, count: 32)
                var given = keys.gpuScanSecret()
                let result = Result { () throws -> [Int] in
                    defer {
                        for i in secret.indices { secret[i] = 0 }
                        given.resetBytes(in: given.startIndex..<given.endIndex)
                        scanner.releaseBuffers()
                    }
                    guard given.count == 32 else { throw WalletError("the scan's secret is not 32 bytes") }
                    for i in 0..<32 { secret[i] = given[given.startIndex + i] }
                    return try entries.withUnsafeBytes { raw in
                        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none)
                        return try scanner.scan(entries: data, secret: secret).positions
                    }
                }
                continuation.resume(with: result)
            }
        }
    }

    /// The scanners a measurement times: the GPU alone (when it is used here) and the CPU's cores.
    public func measured() async -> [Scanner] {
        switch await gpu() {
        case let .success(scanner): return [GPUOnly(scanner: scanner), cpu]
        case .failure: return [cpu]
        }
    }

    /// The GPU's scan alone, with no fallback: a measurement's.
    struct GPUOnly: Scanner, @unchecked Sendable {
        let scanner: MetalScanner
        var name: String { "metal (\(scanner.device.name))" }

        func scan(_ entries: ArraySlice<UInt8>, keys: WalletKeys, progress: (@Sendable (Int, Int) -> Void)?) async throws -> [Int] {
            let hits = try await MetalScan.run(scanner, entries, keys: keys)
            progress?(entries.count / MetalScanner.entryBytes, entries.count / MetalScanner.entryBytes)
            return hits
        }
    }
}

/// The copied scanner runs its calls one after another under a lock of its own, so it is handed to the GPU's thread.
extension MetalScanner: @unchecked Sendable {}

/// Why a scan ran on the CPU and not on the GPU.
struct ScanFallback: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}
