// The scan on the GPU through Metal (`MetalScan`) against the CPU scan (`CoreScanner`, the Rust kernel on the CPU's
// threads): the same matches for UmbraDB's scan vectors and for made-up files of 16,384 and 70,000 entries (and
// 1,000,000 and 2,000,000 when `UMBRA_SCAN_LARGE=1`), with matches placed in them and the cases the GPU's candidate pass
// must refuse; the known scan and the binding that hands the GPU the scalar; and the fallbacks, each a CPU scan with the
// reason in the scanner's name: no Metal device, a known scan with other matches, the app not in the foreground.
//
// `MetalScanLiveTests` (below) scans the commitments file of a real server with a test wallet's keys: skipped unless
// `UMBRA_SCAN_SERVER` names the server and `PSS_MNEMONIC_A` or `PSS_MNEMONIC_B` holds the wallet's words (read from the
// environment only, never printed).
//
// Each comparison prints one line, `SCAN-MEASURE …`, with both scans' microseconds an entry: the figures the README
// records. Runs on a Mac and on an iOS simulator (both on the Mac's GPU); skipped where there is no Metal device.

import Foundation
import Metal
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// A made-up wallet's keys (no real wallet: SHA-256 of a sentence as its Zswap seed).
private func madeUpKeys(_ sentence: String = "umbra-ios-client: the Metal scan's made-up files") throws -> WalletKeys {
    try WalletKeys.fromZswapSeed(seed: Data(Bytes.sha256(Array(sentence.utf8))))
}

/// SplitMix64: the made-up files are the same at every run.
private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

/// p of Jubjub's base field (the BLS12-381 scalar field), little-endian.
private let jubjubBase: [UInt8] = try! Bytes.fromHex("01000000fffffffffe5bfeff02a4bd5305d8a10908d83933487d9d2953a7ed73")

/// The encoding of `P + (0, -1)` for the encoding of `P`: `(-x, -y)`, a point outside the prime-order subgroup when P is
/// in it. y is the low 255 bits, little-endian; the top bit is x's lowest.
private func plusTorsion(_ encoding: ArraySlice<UInt8>) -> [UInt8] {
    var y = Array(encoding)
    let sign = y[31] >> 7
    y[31] &= 0x7F
    var out = [UInt8](repeating: 0, count: 32)
    var borrow = 0
    for i in 0..<32 {
        var d = Int(jubjubBase[i]) - Int(y[i]) - borrow
        borrow = d < 0 ? 1 : 0
        if d < 0 { d += 256 }
        out[i] = UInt8(d)
    }
    out[31] |= (sign ^ 1) << 7
    return out
}

/// The made-up commitments file: entries over a pool of points that pass the ledger's check, random 4-byte tags, the
/// wallet's matches placed at known positions, and every so often an entry of zeros, random bytes for a point, a point
/// of small order (the identity, order 2, order 4), or a pool point plus the point of order 2.
private struct MadeUpFile {
    var bytes: [UInt8]
    /// Where the wallet's matches were placed.
    var placed: [Int]
    /// Where a point outside the prime-order subgroup was given its own value's 4 bytes: a candidate the GPU's subgroup
    /// check must refuse.
    var forced: [Int] = []
}

final class MetalScanTests: XCTestCase {
    private static let smallOrder: [[UInt8]] = [
        try! Bytes.fromHex("0100000000000000000000000000000000000000000000000000000000000000"), // the identity (0, 1)
        try! Bytes.fromHex("00000000fffffffffe5bfeff02a4bd5305d8a10908d83933487d9d2953a7ed73"), // (0, -1), order 2
        [UInt8](repeating: 0, count: 32), // (x, 0), order 4
        [UInt8](repeating: 0, count: 31) + [0x80], // (-x, 0), order 4
    ]

    /// Points the ledger accepts: the fixture chain's, Preprod's first 34, and made-up keys' encryption public keys.
    private func pointPool(_ keys: WalletKeys) throws -> [[UInt8]] {
        var points: [[UInt8]] = []
        let fixture = KnownScan.fixtureChain.file
        for i in 0..<(fixture.count / 36) where fixture[(36 * i)..<(36 * i + 36)].contains(where: { $0 != 0 }) {
            points.append(Array(fixture[(36 * i)..<(36 * i + 32)]))
        }
        let preprod = try hexBytes(try vectorJSON("commitments-file/preprod-0-10000.json")["file"])
        for i in 0..<(preprod.count / 36) { points.append(Array(preprod[(36 * i)..<(36 * i + 32)])) }
        for i in 0..<64 { points.append([UInt8](try madeUpKeys("made-up point \(i)").encryptionPublicKey())) }
        for point in points { XCTAssertNotNil(try RustLibrary.pads(point, keys), "a pool point the ledger refuses") }
        return points
    }

    private func madeUpFile(entries count: Int, keys: WalletKeys, seed: UInt64) throws -> MadeUpFile {
        let pool = try pointPool(keys)
        let pad0 = try pool.map { Array(try XCTUnwrap(try RustLibrary.pads($0, keys))[0..<4]) }
        var rng = SplitMix64(state: seed)
        var bytes = [UInt8](repeating: 0, count: count * 36)
        var placed: [Int] = []
        for i in 0..<count {
            let at = i * 36
            if i % 997 == 500 { continue } // zeros
            if i % 1009 == 7 {
                for k in 0..<36 { bytes[at + k] = UInt8(truncatingIfNeeded: rng.next()) }
                continue
            }
            if i % 1013 == 11 {
                bytes.replaceSubrange(at..<(at + 32), with: Self.smallOrder[(i / 1013) % 4])
                for k in 32..<36 { bytes[at + k] = UInt8(truncatingIfNeeded: rng.next()) }
                continue
            }
            let p = rng.below(pool.count)
            if i % 1019 == 13 {
                bytes.replaceSubrange(at..<(at + 32), with: plusTorsion(pool[p][...]))
            } else {
                bytes.replaceSubrange(at..<(at + 32), with: pool[p])
            }
            if i % 1019 != 13 && (rng.below(2048) == 0 || i == count - 1) {
                bytes.replaceSubrange((at + 32)..<(at + 36), with: pad0[p])
                placed.append(i)
            } else {
                let tag = rng.next()
                for k in 0..<4 { bytes[at + 32 + k] = UInt8(truncatingIfNeeded: tag >> (8 * UInt64(k))) }
            }
        }
        return MadeUpFile(bytes: bytes, placed: placed)
    }

    /// Gives the first points outside the prime-order subgroup their own value's 4 bytes (the GPU's values, read with
    /// the scalar): candidates of the 4-byte test that the subgroup check must refuse.
    private func forceCandidates(_ file: inout MadeUpFile, scanner: MetalScanner, keys: WalletKeys) throws {
        var positions: [Int] = []
        var i = 0
        while i < file.bytes.count / 36 && positions.count < 24 {
            if i % 1013 == 11 || i % 1019 == 13 { positions.append(i) }
            i += 1
        }
        var entries = Data()
        for p in positions { entries.append(contentsOf: file.bytes[(36 * p)..<(36 * p + 36)]) }
        let secret = [UInt8](keys.gpuScanSecret())
        let values = try scanner.scanValues(entries: entries, secret: secret)
        for (k, p) in positions.enumerated() where values[(32 * k)..<(32 * k + 32)].contains(where: { $0 != 0 }) {
            file.bytes.replaceSubrange((36 * p + 32)..<(36 * p + 36), with: values[(32 * k)..<(32 * k + 4)])
            file.forced.append(p)
        }
    }

    private func preparedMetal(_ scan: MetalScan = MetalScan()) async throws -> MetalScan {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device here") }
        let setup = await scan.prepare()
        XCTAssertNil(setup.unavailable, setup.text)
        print("SCAN-SETUP \(setup.text)")
        return scan
    }

    // MARK: - the known scan and the binding

    func testTheKnownScanIsTheVectorsAndTheBindingGivesTheScanSecret() throws {
        let chain = try vectorJSON("commitments-file/fixture-chain.json")
        XCTAssertEqual(KnownScan.fixtureChain.file, try hexBytes(chain["heights"]?.array?.last?["file"]))
        let scan = try vectorJSON("commitments-file/scan.json")
        let a = try XCTUnwrap(scan["wallets"]?.array?.first { $0["name"]?.string == "A" })
        XCTAssertEqual(KnownScan.fixtureChain.secret, try hexBytes(a["secret"]))
        XCTAssertEqual(KnownScan.fixtureChain.matches, ints(a["matches"]))
        for wallet in try XCTUnwrap(scan["wallets"]?.array) {
            let keys = try WalletKeys.fromZswapSeed(seed: Data(try hexBytes(wallet["stream"])))
            XCTAssertEqual([UInt8](keys.gpuScanSecret()), try hexBytes(wallet["secret"]), "wallet \(wallet["name"]?.string ?? "")")
        }
    }

    func testTheKernelsCompileAndPassTheKnownScanThenScanTheVectors() async throws {
        let metal = try await preparedMetal()
        let setup = metal.setupFigures
        XCTAssertNotNil(setup.libraryMs)
        XCTAssertNotNil(setup.checkMs)
        XCTAssertTrue(metal.setup?.hasPrefix("Metal on ") ?? false, metal.setup ?? "")
        let chain = try vectorJSON("commitments-file/fixture-chain.json")
        let file = try hexBytes(chain["heights"]?.array?.last?["file"])
        for wallet in try XCTUnwrap(try vectorJSON("commitments-file/scan.json")["wallets"]?.array) {
            let keys = try WalletKeys.fromZswapSeed(seed: Data(try hexBytes(wallet["stream"])))
            let found = try await metal.scan(file[...], keys: keys, progress: nil)
            XCTAssertEqual(found, ints(wallet["matches"]), "wallet \(wallet["name"]?.string ?? "")")
            XCTAssertTrue(metal.name.hasPrefix("metal ("), metal.name)
        }
        // An empty file and a partial entry, as the CPU scan.
        let keys = try madeUpKeys()
        let none = try await metal.scan([UInt8]()[...], keys: keys, progress: nil)
        XCTAssertEqual(none, [])
        do {
            _ = try await metal.scan([UInt8](repeating: 0, count: 35)[...], keys: keys, progress: nil)
            XCTFail("a partial entry was scanned")
        } catch {}
    }

    /// The time a first launch pays (a salted source the compiler's cache cannot hold) and a later one (the same source
    /// again, cached).
    func testCompileTimeUncachedAndCached() async throws {
        let salted = try await preparedMetal(MetalScan(salt: UInt32.random(in: 1..<UInt32.max))).setupFigures
        let again = try await preparedMetal(MetalScan()).setupFigures
        let cached = try await preparedMetal(MetalScan()).setupFigures
        func total(_ s: MetalScan.Setup) -> String { String(format: "%.0f ms (source %.0f, pipelines %.0f)", s.libraryMs! + s.pipelinesMs!, s.libraryMs!, s.pipelinesMs!) }
        print("SCAN-COMPILE uncached \(total(salted)); cached \(total(again)), again \(total(cached))")
    }

    // MARK: - made-up files

    private func compare(entries count: Int, seed: UInt64) async throws {
        let metal = try await preparedMetal()
        let keys = try madeUpKeys()
        var file = try madeUpFile(entries: count, keys: keys, seed: seed)
        try forceCandidates(&file, scanner: try XCTUnwrap(metal.preparedScanner), keys: keys)
        XCTAssertFalse(file.forced.isEmpty, "no candidate outside the subgroup was made")
        let cpu = CoreScanner()
        var started = monotonicMilliseconds()
        let byCPU = try await cpu.scan(file.bytes[...], keys: keys, progress: nil)
        let cpuMs = monotonicMilliseconds() - started
        // Metal: a first call, and the best of two more for the smaller files.
        var gpuMs = Double.infinity
        var byGPU: [Int] = []
        for _ in 0..<(count <= 100_000 ? 3 : 1) {
            started = monotonicMilliseconds()
            byGPU = try await metal.scan(file.bytes[...], keys: keys, progress: nil)
            gpuMs = Swift.min(gpuMs, monotonicMilliseconds() - started)
            XCTAssertTrue(metal.name.hasPrefix("metal ("), metal.name)
        }
        XCTAssertEqual(byGPU, byCPU, "\(count) entries: the Metal scan's matches differ from the CPU scan's")
        XCTAssertTrue(Set(file.placed).isSubset(of: Set(byCPU)), "\(count) entries: a placed match was not found")
        XCTAssertTrue(Set(file.forced).isDisjoint(with: Set(byGPU)), "\(count) entries: a point outside the subgroup matched")
        print(String(format: "SCAN-MEASURE entries=%d matches=%d placed=%d refused=%d metal=%.2fus (%.0f ms) cpu=%.2fus (%.0f ms, %@)", count, byGPU.count,
                     file.placed.count, file.forced.count, gpuMs * 1000 / Double(count), gpuMs, cpuMs * 1000 / Double(count), cpuMs, cpu.name))
    }

    func testMadeUpFileOf16384Entries() async throws { try await compare(entries: 16_384, seed: 1) }
    func testMadeUpFileOf70000Entries() async throws { try await compare(entries: 70_000, seed: 2) }

    func testMadeUpFileOf1000000Entries() async throws {
        guard ProcessInfo.processInfo.environment["UMBRA_SCAN_LARGE"] == "1" else { throw XCTSkip("UMBRA_SCAN_LARGE=1 runs it") }
        try await compare(entries: 1_000_000, seed: 3)
    }

    func testMadeUpFileOf2000000Entries() async throws {
        guard ProcessInfo.processInfo.environment["UMBRA_SCAN_LARGE"] == "1" else { throw XCTSkip("UMBRA_SCAN_LARGE=1 runs it") }
        try await compare(entries: 2_000_000, seed: 4)
    }

    // MARK: - the fallbacks

    private func fixtureScan(_ scan: MetalScan) async throws -> [Int] {
        let wallet = try XCTUnwrap(try vectorJSON("commitments-file/scan.json")["wallets"]?.array?.first)
        let keys = try WalletKeys.fromZswapSeed(seed: Data(try hexBytes(wallet["stream"])))
        let found = try await scan.scan(KnownScan.fixtureChain.file[...], keys: keys, progress: nil)
        XCTAssertEqual(found, ints(wallet["matches"]))
        return found
    }

    func testNoMetalDeviceScansOnTheCPU() async throws {
        let scan = MetalScan(device: nil, cpu: CoreScanner(threads: 2))
        let setup = await scan.prepare()
        XCTAssertEqual(setup.unavailable, "no Metal device")
        _ = try await fixtureScan(scan)
        XCTAssertEqual(scan.name, "cpu (2 threads), Metal not used: no Metal device")
        XCTAssertEqual(scan.setup, "Metal not used: no Metal device.")
        let measured = await scan.measured()
        XCTAssertEqual(measured.map(\.name), ["cpu (2 threads)"])
    }

    func testAKnownScanWithOtherMatchesScansOnTheCPU() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device here") }
        let known = KnownScan.fixtureChain
        let wrong = KnownScan(file: known.file, secret: known.secret, matches: [0, 1, 2])
        let scan = MetalScan(cpu: CoreScanner(threads: 2), known: wrong)
        let setup = await scan.prepare()
        XCTAssertEqual(setup.unavailable, "the known scan gave other matches (0, 1, 2, 6, 8, 9, 11, 12, 13 where 0, 1, 2 are known)")
        _ = try await fixtureScan(scan)
        XCTAssertTrue(scan.name.hasPrefix("cpu (2 threads), Metal not used: the known scan gave other matches"), scan.name)
    }

    func testAScanOutsideTheForegroundIsTheCPUsAndTheGPUIsUsedOnReturn() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device here") }
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            var on: Bool {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }
        let foreground = Flag()
        let scan = MetalScan(cpu: CoreScanner(threads: 2), foreground: { foreground.on })
        // Not prepared in the background: nothing is compiled, and the next call tries again.
        let deferred = await scan.prepare()
        XCTAssertNil(deferred.device)
        XCTAssertEqual(scan.setup, "Metal not prepared yet.")
        _ = try await fixtureScan(scan)
        XCTAssertEqual(scan.name, "cpu (2 threads), Metal not used: the app was not in the foreground")
        foreground.on = true
        _ = try await fixtureScan(scan)
        XCTAssertTrue(scan.name.hasPrefix("metal ("), scan.name)
        foreground.on = false
        _ = try await fixtureScan(scan)
        XCTAssertEqual(scan.name, "cpu (2 threads), Metal not used: the app was not in the foreground")
    }

    /// The wallet's measurement times the GPU alone and the CPU's threads; the CPU's up to 100,000 entries.
    func testTheMeasurementTimesBothScans() async throws {
        let metal = try await preparedMetal(MetalScan(cpu: CoreScanner(threads: 2)))
        let names = await metal.measured().map(\.name)
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names[0].hasPrefix("metal ("))
        XCTAssertEqual(names[1], "cpu (2 threads)")
    }
}

/// The commitments file of a real server, scanned with a test wallet's keys by both scans.
final class MetalScanLiveTests: XCTestCase {
    func testTheServersCommitmentsFileGivesTheSameMatches() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["UMBRA_SCAN_SERVER"] else { throw XCTSkip("UMBRA_SCAN_SERVER names the server") }
        guard let name = ["PSS_MNEMONIC_A", "PSS_MNEMONIC_B"].first(where: { env[$0] != nil }), let secret = env[name] else {
            throw XCTSkip("PSS_MNEMONIC_A or PSS_MNEMONIC_B holds a test wallet's words")
        }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device here") }
        let keys = try keysFromSecret(secret)
        var options = WalletOptions()
        options.dust = false
        let wallet = try Wallet.withKeys(server: server, keys: keys, options: options)
        let report = try await wallet.sync()
        XCTAssertNil(report.error)
        let file = wallet.shielded.commitments
        XCTAssertGreaterThan(file.count, 0)
        let metal = MetalScan()
        _ = await metal.prepare()
        let cpu = CoreScanner()
        var started = monotonicMilliseconds()
        let byCPU = try await cpu.scan(file[...], keys: keys, progress: nil)
        let cpuMs = monotonicMilliseconds() - started
        var gpuMs = Double.infinity
        var byGPU: [Int] = []
        for _ in 0..<3 {
            started = monotonicMilliseconds()
            byGPU = try await metal.scan(file[...], keys: keys, progress: nil)
            gpuMs = Swift.min(gpuMs, monotonicMilliseconds() - started)
        }
        XCTAssertTrue(metal.name.hasPrefix("metal ("), metal.name)
        XCTAssertEqual(byGPU, byCPU)
        let count = file.count / 36
        let wallet_ = name == "PSS_MNEMONIC_A" ? "A" : "B"
        print(String(format: "SCAN-LIVE wallet=%@ height=%d entries=%d matches=%d metal=%.2fus (%.0f ms) cpu=%.2fus (%.0f ms, %@)", wallet_,
                     wallet.shielded.state.manifest?.height ?? -1, count, byGPU.count, gpuMs * 1000 / Double(count), gpuMs, cpuMs * 1000 / Double(count), cpuMs, cpu.name))
    }
}
