// The Dust spend file as the wallet keeps it (`Sync/Dust.swift`): its bytes as read from the server, decoded into
// columns at each start and after each read, never stored decoded; read from the start of the chunk holding the copy's
// next entry through the index `spends-chunks`, by tail, the further ranges naming the first answer's `ETag`; a store of
// an earlier layout dropped. Against a stand-in file route and spend files made here by a test encoder of the chunk
// format (`dust/spend-file.md`; fees written in full, which the decoder takes). Needs no server.
//
// With `UMBRA_SPENDS_FILE` naming a spend file (Mainnet's, 1,264,762 entries, made with UmbraDB's encoder), the time to
// decode it and to hash it is printed (`SPENDS-TIMING`).

import Foundation
import UmbraClient
@testable import UmbraWallet
import XCTest

/// One entry for the test encoder.
struct TestSpend {
    let prefix: [UInt8]
    let declaredTime: Int
    let fee: UInt64
    let position: Int
}

/// A chunk of the spend file's format holding `entries`, the first being entry `first` of the file.
func encodeTestSpendChunk(first: Int, firstHeight: Int, _ entries: [TestSpend]) -> [UInt8] {
    func uint(_ v: Int) -> [UInt8] { encodeLEB128(UInt64(v)) }
    var out = Array(spendMagic.utf8)
    out += uint(first) + uint(entries.count) + [UInt8(spendPrefixBytes)] + uint(firstHeight) + uint(entries[0].declaredTime) + uint(entries[0].position)
    for e in entries { out += e.prefix }
    out += uint(0)
    var times: [UInt8] = []
    var fees: [UInt8] = []
    var positions: [UInt8] = []
    for (i, e) in entries.enumerated() {
        let step = i == 0 ? 0 : e.declaredTime - entries[i - 1].declaredTime
        times += uint(step >= 0 ? 2 * step : 2 * -step - 1)
        fees += uint(0) + encodeLEB128(e.fee)
        positions += uint(i == 0 ? 0 : e.position - entries[i - 1].position - 1)
    }
    for column in [times, fees, positions] { out += uint(column.count) + column }
    return out
}

/// `n` made-up spends from entry `from` on: prefixes, times, fees and rising positions drawn from the entry's number.
func testSpends(_ range: Range<Int>, seed: Int = 0) -> [TestSpend] {
    range.map { i in
        let x = UInt64(truncatingIfNeeded: (i &+ seed) &* 2_654_435_761)
        return TestSpend(prefix: Bytes.littleEndian(x, count: 4), declaredTime: 1_794_000_000 + i * 6 - Int(x % 5), fee: x % 1_000_000_000_000,
                         position: 3 * i + 1)
    }
}

/// The spend file of `entries` entries, in chunks of 4,096, and its index.
func testSpendFile(entries: Int, seed: Int = 0) -> (file: [UInt8], index: [UInt8]) {
    var file: [UInt8] = []
    var index: [UInt8] = []
    var first = 0
    while first < entries {
        let count = Swift.min(spendChunkEntries, entries - first)
        index += Bytes.littleEndian(UInt64(file.count), count: 8)
        file += encodeTestSpendChunk(first: first, firstHeight: 100 + first, testSpends(first..<(first + count), seed: seed))
        first += count
    }
    return (file, index)
}

final class SpendFileTests: XCTestCase {
    typealias TailServer = ModuleClientTests.TailServer

    /// A stand-in of `mod-dust`'s `spends` and `spends-chunks` routes.
    final class SpendRoutes: @unchecked Sendable {
        let spends: TailServer
        let index: TailServer

        init(entries: Int, limit: Int = 1 << 20) {
            let made = testSpendFile(entries: entries)
            spends = TailServer(file: made.file, limit: limit)
            spends.etagOf = SpendFileTests.spendsEtag
            index = TailServer(file: made.index, limit: limit)
        }

        /// The file grows to `entries`: its last chunk rewritten, new chunks after it.
        func grow(to entries: Int) {
            let made = testSpendFile(entries: entries)
            spends.file = made.file
            index.file = made.index
        }

        var transport: StandInTransport {
            StandInTransport { request, _ in
                request.url.path.hasSuffix("/file/spends-chunks") ? self.index.answer(request) : self.spends.answer(request)
            }
        }
    }

    /// The test chain's genesis and era, which the wallet's copy is of.
    static let genesis = String(repeating: "0d", count: 32)
    static let era = 2

    /// The spend file's etag on the test chain.
    static func spendsEtag(_ bytes: [UInt8]) -> String {
        try! fileEtag(genesis: genesis, era: era, module: "mod-dust", name: "spends", bytes: bytes)
    }

    private func dustWallet(_ storage: Storage = MemoryStorage()) throws -> DustWallet {
        let file = try WalletStateFile(storage: storage, key: "wallet/w/s/wallet.plist")
        let wallet = DustWallet(storage: storage, prefix: "wallet/w/s/dust", stateFile: file)
        wallet.state.genesis = SpendFileTests.genesis
        wallet.state.eraFirstHeight = SpendFileTests.era
        return wallet
    }

    /// A read of the spend file, applied; the manifest is never asked (no difference expected).
    @discardableResult
    private func readSpends(_ client: ModuleClient, _ wallet: DustWallet) async throws -> SpendsRead? {
        let read = try await UmbraWallet.readSpends(client, wallet, identity: { XCTFail("no manifest expected") })
        if let read { try wallet.apply(read) }
        return read
    }

    func testTheTestEncoderWritesChunksTheDecoderReads() throws {
        let entries = testSpends(4093..<4098)
        let chunk = try decodeSpendChunk(encodeTestSpendChunk(first: 4093, firstHeight: 7, entries))
        XCTAssertEqual(chunk.first, 4093)
        XCTAssertEqual(chunk.firstHeight, 7)
        XCTAssertEqual(chunk.declaredTimes, entries.map(\.declaredTime))
        XCTAssertEqual(chunk.positions, entries.map(\.position))
        XCTAssertEqual(chunk.fees, entries.map { Unsigned128($0.fee) })
        XCTAssertEqual(chunk.prefixes, entries.flatMap(\.prefix))
        let made = testSpendFile(entries: 9000)
        XCTAssertEqual(try decodeSpendChunks(made.file).map(\.count), [4096, 4096, 808])
        XCTAssertEqual(try spendIndexStarts(made.index).count, 3)
    }

    func testTheColumnsLookups() throws {
        var spends = SpendColumns(first: 4096)
        spends.append(prefixes: [7, 9, 7, 0xffff_ffff], declaredTimes: [1_794_000_000, 1_793_999_990, 1_794_000_100, 0], positions: [7, 8, 20, 21],
                      fees: [5000, Unsigned128(high: 1, low: 1), .max, .zero])
        XCTAssertEqual(spends.heldBytes, 4 * 36)
        XCTAssertEqual([0, 6, 7, 8, 20, 21].map(spends.firstAbove), [0, 0, 1, 2, 3, 4])
        XCTAssertEqual(spends.index(of: 7, from: 0), 0)
        XCTAssertEqual(spends.index(of: 7, from: 1), 2)
        XCTAssertNil(spends.index(of: 7, from: 1, upTo: 2), "the walk's bound")
        XCTAssertNil(spends.index(of: 7, from: 3))
        XCTAssertNil(spends.index(of: 9, from: 9))
        spends.keep(2)
        XCTAssertEqual(spends.positions, [7, 8])
    }

    func testAFirstReadThenTheChunkStillFillingAndANewChunk() async throws {
        let routes = SpendRoutes(entries: 9000)
        let transport = routes.transport
        let client = ModuleClient(base: "http://stand-in", module: .dust, transport: transport, meter: Meter())
        let wallet = try dustWallet()
        let read = try await readSpends(client, wallet)
        XCTAssertEqual(wallet.spendsFile, routes.spends.file)
        XCTAssertEqual(read?.checked, true, "held from the first entry: checked against the ETag")
        XCTAssertEqual(wallet.spendsFileHeld, 9000)
        XCTAssertEqual(wallet.spends.positions, testSpends(0..<9000).map(\.position))
        XCTAssertEqual(transport.sent.map { "\($0.url.lastPathComponent) \($0.headers["Range"]!)" }, ["spends-chunks bytes=0-", "spends bytes=0-"])
        // A block: chunk 2 fills to 4,096 and chunk 3 opens. The read goes on from chunk 2's start, its 808 entries skipped.
        routes.grow(to: 12_500)
        let starts = try spendIndexStarts(routes.index.file)
        _ = try await readSpends(client, wallet)
        XCTAssertEqual(transport.sent.suffix(2).map { "\($0.url.lastPathComponent) \($0.headers["Range"]!)" },
                       ["spends-chunks bytes=16-", "spends bytes=\(starts[2])-"])
        XCTAssertEqual(wallet.spendsFile, routes.spends.file)
        XCTAssertEqual(wallet.spendsFileHeld, 12_500)
        XCTAssertEqual(wallet.spends.positions, testSpends(0..<12_500).map(\.position))
        XCTAssertEqual(wallet.spends.fees, testSpends(0..<12_500).map { Unsigned128($0.fee) })
    }

    func testAWalletHolding5000EntriesReadsFromChunkOne() async throws {
        let routes = SpendRoutes(entries: 5000)
        let client = ModuleClient(base: "http://stand-in", module: .dust, transport: routes.transport, meter: Meter())
        let wallet = try dustWallet()
        try await readSpends(client, wallet)
        routes.grow(to: 6000)
        let transport = routes.transport
        let again = ModuleClient(base: "http://stand-in", module: .dust, transport: transport, meter: Meter())
        try await readSpends(again, wallet)
        XCTAssertEqual(transport.sent.map { "\($0.url.lastPathComponent) \($0.headers["Range"]!)" },
                       ["spends-chunks bytes=8-", "spends bytes=\(try spendIndexStarts(routes.index.file)[1])-"])
        XCTAssertEqual(wallet.spends.count, 6000)
        XCTAssertEqual(Array(wallet.spends.positions.suffix(1000)), testSpends(5000..<6000).map(\.position))
    }

    func testAWalletHolding8192EntriesAndNoNewSpendGetsA416() async throws {
        let routes = SpendRoutes(entries: 8192)
        let client = ModuleClient(base: "http://stand-in", module: .dust, transport: routes.transport, meter: Meter())
        let wallet = try dustWallet()
        try await readSpends(client, wallet)
        let transport = routes.transport
        let tail = try await readSpends(ModuleClient(base: "http://stand-in", module: .dust, transport: transport, meter: Meter()), wallet)
        XCTAssertNil(tail, "no chunk past the copy's")
        XCTAssertEqual(transport.sent.map { $0.headers["Range"]! }, ["bytes=16-"], "the index alone: a 416")
        XCTAssertEqual(wallet.spendsFileHeld, 8192)
    }

    func testATailOfTwoAnswersAndABlockBetweenThemReadsTheChunkAgain() async throws {
        let routes = SpendRoutes(entries: 6000, limit: 20_000)
        let client = ModuleClient(base: "http://stand-in", module: .dust, transport: routes.transport, meter: Meter())
        let wallet = try dustWallet()
        try await readSpends(client, wallet)
        // Next read: from chunk 1's start; a block lands after its first answer.
        routes.grow(to: 7000)
        let chunkOne = try spendIndexStarts(routes.index.file)[1]
        let fresh = TailServer(file: routes.spends.file, limit: 20_000)
        fresh.etagOf = SpendFileTests.spendsEtag
        fresh.after = { s, n in if n == 1 { s.file = testSpendFile(entries: 7100).file } }
        let index = routes.index
        let transport = StandInTransport { request, _ in request.url.path.hasSuffix("/file/spends-chunks") ? index.answer(request) : fresh.answer(request) }
        try await readSpends(ModuleClient(base: "http://stand-in", module: .dust, transport: transport, meter: Meter()), wallet)
        let spends = transport.sent.filter { $0.url.lastPathComponent == "spends" }
        XCTAssertEqual(spends.first?.headers["Range"], "bytes=\(chunkOne)-")
        XCTAssertNil(spends.first?.headers["If-Match"])
        XCTAssertNotNil(spends[1].headers["If-Match"], "the further range names the first answer's ETag")
        XCTAssertEqual(spends[2].headers["Range"], "bytes=\(chunkOne)-", "the 412 reads again from the chunk")
        XCTAssertNil(spends[2].headers["If-Match"])
        XCTAssertEqual(wallet.spendsFile, fresh.file)
        XCTAssertEqual(wallet.spends.count, 7100)
    }

    func testTheStoreKeepsTheBytesAndAStoreOfAnEarlierLayoutIsDropped() async throws {
        let storage = MemoryStorage()
        let routes = SpendRoutes(entries: 5000)
        let wallet = try dustWallet(storage)
        try await readSpends(ModuleClient(base: "http://stand-in", module: .dust, transport: routes.transport, meter: Meter()), wallet)
        // An entry a topic message brought, in memory only.
        wallet.spends.append(prefixes: [1], declaredTimes: [1], positions: [20_000], fees: [.zero])
        try wallet.save()
        XCTAssertEqual(try storage.read("wallet/w/s/dust/spends-file"), Data(routes.spends.file))
        XCTAssertNil(try storage.read("wallet/w/s/dust/spends"), "no decoded copy is stored")
        let again = try dustWallet(storage)
        try again.load()
        XCTAssertEqual(again.spendsFile, routes.spends.file)
        XCTAssertEqual(again.spends.count, 5000, "decoded from the bytes; the message's entry was not stored")
        XCTAssertEqual(again.spends.positions, testSpends(0..<5000).map(\.position))
        // A store written by an earlier build (no format, the entries decoded under `spends`): dropped at the load.
        let old = MemoryStorage()
        let oldFile = try WalletStateFile(storage: old, key: "wallet/w/s/wallet.plist")
        try oldFile.update {
            $0.dust = DustStored(format: nil, genesis: "g", eraFirstHeight: 2, manifest: nil, start: [0, 0], scanned: 3, changesHeld: nil, candidates: [],
                                 chains: [], spendsFileStart: nil)
        }
        try old.write("wallet/w/s/dust/spends", Data([1, 2, 3]))
        try old.write("wallet/w/s/dust/map", Data([4, 5, 6, 7]))
        let dropped = try dustWallet(old)
        try dropped.load()
        XCTAssertEqual(dropped.state.scanned, 0)
        XCTAssertTrue(dropped.map.isEmpty)
        XCTAssertEqual(try old.keys(prefix: "wallet/w/s/dust/"), [])
        XCTAssertNil(try WalletStateFile(storage: old, key: "wallet/w/s/wallet.plist").record.dust)
    }

    /// The time to decode and to hash a spend file of Mainnet's size, with `UMBRA_SPENDS_FILE`.
    func testTheTimeToDecodeAndHashAFileOfMainnetsSize() throws {
        guard let path = ProcessInfo.processInfo.environment["UMBRA_SPENDS_FILE"] else { throw XCTSkip("UMBRA_SPENDS_FILE names the file") }
        let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        var decode: [Double] = []
        var hash: [Double] = []
        var count = 0
        for _ in 0..<5 {
            var t = monotonicMilliseconds()
            count = try spendColumns(file: bytes, first: 0).count
            decode.append(monotonicMilliseconds() - t)
            t = monotonicMilliseconds()
            _ = ContentHash(of: bytes).digest
            hash.append(monotonicMilliseconds() - t)
        }
        func text(_ ms: [Double]) -> String { "median \(String(format: "%.1f", ms.sorted()[2])) ms (\(ms.map { String(format: "%.1f", $0) }.joined(separator: ", ")))" }
        print("SPENDS-TIMING entries \(count) bytes \(bytes.count) decode \(text(decode)) sha256 \(text(hash))")
        XCTAssertEqual(count, 1_264_762)
    }
}
