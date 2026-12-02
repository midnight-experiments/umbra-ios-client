// The check of a copy against the `ETag` of the answer that reached the file's end (`Sync/FileCheck.swift`, the spend
// file's in `Sync/Dust.swift`): equal, the tail appended; different, nothing appended, the manifest asked, the file read
// whole again; another chain or era, the sync starts again; a `416` of a size below the copy, nothing read; a copy held
// from a date's pointer, not checked. The running hash gives what a hash of the whole gives. Against a stand-in file
// route. Needs no server.

import Foundation
import UmbraClient
@testable import UmbraWallet
import XCTest

final class FileCheckTests: XCTestCase {
    typealias TailServer = ModuleClientTests.TailServer

    private let context = FileEtagContext(genesis: String(repeating: "5e", count: 32), era: 0, module: "mod-shielded", name: "commitments")

    private func file(_ n: Int, seed: UInt8 = 3) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: $0 * 13) &+ seed } }

    /// A stand-in `commitments` route whose ETag is the file's etag of `context`.
    private func server(_ bytes: [UInt8], context: FileEtagContext? = nil, limit: Int = 1 << 20) -> (TailServer, StandInTransport, ModuleClient) {
        let s = TailServer(file: bytes, limit: limit)
        let c = context ?? self.context
        s.etagOf = { try! fileEtag(c, bytes: $0) }
        let t = StandInTransport { request, _ in s.answer(request) }
        return (s, t, ModuleClient(base: "http://stand-in", module: .shielded, transport: t, meter: Meter()))
    }

    func testTheRunningHashGivesTheWholesHash() {
        let bytes = file(10_000)
        var hash = RunningHash()
        XCTAssertEqual(hash.digest(Array(bytes[..<4000])), Bytes.sha256(bytes[..<4000]))
        XCTAssertEqual(hash.count, 4000)
        XCTAssertEqual(hash.digest(bytes, upTo: 6000, then: bytes[6000...]), Bytes.sha256(bytes))
        XCTAssertEqual(hash.count, 6000, "the tail is hashed on a copy")
        // A copy shorter than what was hashed (put back after a failed sync): hashed again from its start.
        XCTAssertEqual(hash.digest(Array(bytes[..<100])), Bytes.sha256(bytes[..<100]))
        XCTAssertEqual(hash.count, 100)
    }

    func testEqualTheTailIsAppended() async throws {
        let whole = file(36 * 50)
        let (_, transport, client) = server(whole, limit: 500)
        let held = Array(whole[..<(36 * 20)])
        let read = try await readTail(client, "commitments", held: held, align: 36, context: context, hash: RunningHash(),
                                      identity: { XCTFail("no manifest on an equal ETag") })
        XCTAssertEqual(read.kind, .append)
        XCTAssertTrue(read.checked)
        XCTAssertEqual(read.bytes, Array(whole[(36 * 20)...]))
        XCTAssertEqual(read.hash.count, held.count, "the running hash caught up to the copy")
        XCTAssertEqual(transport.sent.first?.headers["Range"], "bytes=720-")
        XCTAssertTrue(transport.sent.allSatisfy { $0.headers["If-Match"] == nil })
    }

    func testA416OfTheSizeHeldIsCheckedToo() async throws {
        let whole = file(36 * 5)
        let (_, _, client) = server(whole)
        let read = try await readTail(client, "commitments", held: whole, align: 36, context: context, hash: RunningHash(), identity: { XCTFail("no manifest") })
        XCTAssertEqual(read.kind, .append)
        XCTAssertTrue(read.bytes.isEmpty)
        XCTAssertTrue(read.checked, "the 416's ETag equals the copy's own")
    }

    func testADifferenceAppendsNothingAsksTheManifestAndReadsTheFileWhole() async throws {
        let whole = file(36 * 30)
        let (_, transport, client) = server(whole)
        var held = Array(whole[..<(36 * 10)])
        held[7] ^= 1
        var asked = 0
        let read = try await readTail(client, "commitments", held: held, align: 36, context: context, hash: RunningHash(), identity: { asked += 1 })
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(read.kind, .replace)
        XCTAssertEqual(read.bytes, whole, "the file read whole takes the copy's place")
        XCTAssertEqual(transport.sent.map { $0.headers["Range"]! }, ["bytes=360-", "bytes=0-"])
    }

    func testAnotherChainOrEraStartsTheSyncAgain() async throws {
        // The server's file is of another genesis: its ETag is not the copy's, and the manifest says so.
        let other = FileEtagContext(genesis: String(repeating: "77", count: 32), era: 0, module: "mod-shielded", name: "commitments")
        let whole = file(36 * 30)
        let (_, transport, client) = server(whole, context: other)
        do {
            _ = try await readTail(client, "commitments", held: Array(whole[..<360]), align: 36, context: context, hash: RunningHash(),
                                   identity: { throw SyncRestart(why: .genesis, message: "another chain") })
            XCTFail("a restart")
        } catch let error as SyncRestart {
            XCTAssertEqual(error.why, .genesis)
        }
        XCTAssertEqual(transport.sent.count, 1, "nothing read whole")
    }

    func testAFileThatStillDoesNotHashIsAnError() async throws {
        let whole = file(36 * 30)
        let s = TailServer(file: whole, limit: 1 << 20)
        s.etagOf = { _ in String(repeating: "ab", count: 32) }
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: StandInTransport { r, _ in s.answer(r) }, meter: Meter())
        do {
            _ = try await readTail(client, "commitments", held: Array(whole[..<360]), align: 36, context: context, hash: RunningHash(), identity: {})
            XCTFail("an error")
        } catch let error as WalletError {
            XCTAssertEqual(error.message, "file/commitments read whole does not hash to its ETag")
        }
    }

    func testA416BelowTheCopyReadsNothingNew() async throws {
        let whole = file(36 * 30)
        let (_, _, client) = server(Array(whole[..<(36 * 10)]))
        var asked = 0
        let read = try await readTail(client, "commitments", held: whole, align: 36, context: context, hash: RunningHash(), identity: { asked += 1 })
        XCTAssertEqual(asked, 1, "the manifest says whether the chain or era changed")
        XCTAssertEqual(read.kind, .behind)
        XCTAssertTrue(read.bytes.isEmpty)
    }

    func testACopyHeldFromADateIsNotChecked() async throws {
        let whole = file(36 * 30)
        let (_, transport, client) = server(whole)
        let read = try await readTail(client, "commitments", held: Array(whole[360..<720]), heldFrom: 360, align: 36, context: nil, hash: RunningHash(),
                                      identity: { XCTFail("no manifest") })
        XCTAssertEqual(read.kind, .append)
        XCTAssertFalse(read.checked)
        XCTAssertEqual(read.bytes, Array(whole[720...]))
        XCTAssertEqual(transport.sent.first?.headers["Range"], "bytes=720-")
    }

    func testTheSpendFileOfADifferentCopyIsReadWholeAgain() async throws {
        let routes = SpendFileTests.SpendRoutes(entries: 6000)
        let storage = MemoryStorage()
        let wallet = DustWallet(storage: storage, prefix: "wallet/w/s/dust", stateFile: try WalletStateFile(storage: storage, key: "wallet/w/s/wallet.plist"))
        wallet.state.genesis = SpendFileTests.genesis
        wallet.state.eraFirstHeight = SpendFileTests.era
        let client = ModuleClient(base: "http://stand-in", module: .dust, transport: routes.transport, meter: Meter())
        let firstRead = try await readSpends(client, wallet, identity: { XCTFail("no manifest") })
        try wallet.apply(try XCTUnwrap(firstRead))
        // A full chunk of the copy differs from the server's (a byte of its first prefix); the server's file grows.
        var copy = wallet.spendsFile
        copy[30] ^= 1
        wallet.spendsFile = copy
        wallet.spendsHash = RunningHash()
        routes.grow(to: 7000)
        let transport = routes.transport
        var asked = 0
        let again = try await readSpends(ModuleClient(base: "http://stand-in", module: .dust, transport: transport, meter: Meter()), wallet,
                                         identity: { asked += 1 })
        let read = try XCTUnwrap(again)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(read.chunk, 0)
        XCTAssertTrue(read.checked)
        try wallet.apply(read)
        XCTAssertEqual(wallet.spendsFile, routes.spends.file)
        XCTAssertEqual(wallet.spends.count, 7000)
        XCTAssertEqual(transport.sent.filter { $0.url.lastPathComponent == "spends" }.map { $0.headers["Range"]! }.last, "bytes=0-")
    }
}
