// The connector's parts with no web view (spec 00099, Part 4; `Sources/UmbraWallet/Connector/Connector.swift`): what
// crosses the bridge, the calls' refusals, the gate that ties a call to one document of the page's main frame, the
// approvals one at a time (a logout during one among them), the turns of an ended document, the dApps' addresses, and
// Bech32m as the web wallet writes a key. The keys are made from a fixed test phrase, public.

import Foundation
import PsClient
import UmbraWallet
import XCTest

final class ConnectorTests: XCTestCase {
    // MARK: - values

    func testValuesCrossTheBridgeAsTheInjectedScriptWritesThem() throws {
        let body: [String: Any] = [
            "token": "t", "method": "prove",
            "args": ["pp-1", ["$bytes": Data([1, 2, 255]).base64EncodedString()], "contract/increment", ["$bigint": "-12345678901234567890"],
                     ["$undefined": true], NSNull(), true, 2.5, ["keyMaterial": "kmp-1"]] as [Any],
        ]
        let call = try ConnectorCall.read(body)
        XCTAssertEqual(call.method, "prove")
        XCTAssertEqual(call.args, [.string("pp-1"), .bytes(Data([1, 2, 255])), .string("contract/increment"), .bigint("-12345678901234567890"),
                                   .undefined, .null, .bool(true), .number(2.5), .object(["keyMaterial": .string("kmp-1")])])
        XCTAssertEqual(call.arg(20), .undefined)
        // A reply as the script reads it, and back.
        let value = PageValue.object(["tx": .string("00ff"), "proof": .bytes(Data([9, 8])), "cap": .bigint("10"), "skip": .array([.undefined, .bigint("3")])])
        XCTAssertEqual(PageValue.of(value.reply), value)
        let reply = connectorReply(.failure(ConnectorError(.rejected, "the user refused: connect")))
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual((reply["error"] as? [String: String])?["code"], "Rejected")
        // Shapes the bridge does not carry: bytes that are not base64, a big integer that is not one.
        XCTAssertNil(PageValue.of(["$bytes": "not base64!"]))
        XCTAssertNil(PageValue.of(["$bigint": "12a"]))
    }

    func testACallThatIsMalformedOrNamesNoMethodIsRefusedAsTheWebWalletsBridgeRefusesIt() {
        func refusal(_ body: Any) -> ConnectorError? {
            do {
                _ = try ConnectorCall.read(body)
                return nil
            } catch {
                return error as? ConnectorError
            }
        }
        let malformed = ConnectorError(.invalidRequest, "a malformed call: it needs a method name and an array of arguments")
        XCTAssertEqual(refusal(["token": "t", "method": "connect"]), malformed)
        XCTAssertEqual(refusal(["token": "t", "args": []]), malformed)
        XCTAssertEqual(refusal(["method": "connect", "args": []]), malformed)
        XCTAssertEqual(refusal("connect"), malformed)
        XCTAssertEqual(refusal(["token": "t", "method": "stealKeys", "args": []]),
                       ConnectorError(.invalidRequest, "stealKeys is not a method of the DApp Connector API"))
        XCTAssertNil(refusal(["token": "t", "method": "getTxHistory", "args": [1, 10]]))
        XCTAssertEqual(ConnectorAPI.notImplementedReason("signData"), "signData is not implemented by this wallet yet")
        XCTAssertTrue(ConnectorAPI.isHandle("kmp-1"))
        XCTAssertFalse(ConnectorAPI.isHandle("kmp 1"))
        XCTAssertFalse(ConnectorAPI.isHandle(String(repeating: "a", count: 65)))
    }

    // MARK: - the gate

    @MainActor
    func testACallFromAFrameAnotherOriginOrAnEarlierDocumentIsRefused() throws {
        var n = 0
        let gate = ConnectorGate(makeToken: {
            n += 1
            return "token-\(n)"
        })
        let origin = "http://127.0.0.1:5173"
        XCTAssertThrowsError(try gate.hello(origin: origin, isMainFrame: false)) {
            XCTAssertEqual($0 as? ConnectorError, ConnectorError(.invalidRequest, "the wallet answers the page's main frame only"))
        }
        XCTAssertThrowsError(try gate.hello(origin: "file://", isMainFrame: true))
        let first = try gate.hello(origin: origin, isMainFrame: true)
        XCTAssertEqual(first.token, "token-1")
        XCTAssertFalse(first.replaced)
        XCTAssertEqual(try gate.admit(token: "token-1", origin: origin, isMainFrame: true).origin, origin)
        // A frame, another origin, a made-up token.
        XCTAssertThrowsError(try gate.admit(token: "token-1", origin: origin, isMainFrame: false))
        XCTAssertThrowsError(try gate.admit(token: "token-1", origin: "https://other.example", isMainFrame: true)) {
            XCTAssertEqual($0 as? ConnectorError,
                           ConnectorError(.invalidRequest, "the call comes from https://other.example, not from http://127.0.0.1:5173, the page the wallet answers"))
        }
        XCTAssertThrowsError(try gate.admit(token: "token-0", origin: origin, isMainFrame: true)) {
            XCTAssertEqual(($0 as? ConnectorError)?.code, .disconnected)
        }

        // A navigation that fails leaves the document; one that commits ends it, also when a second navigation started
        // before the first was reported failed.
        gate.navigationStarted("first")
        XCTAssertFalse(gate.navigationEnded("first", committed: false))
        XCTAssertNoThrow(try gate.admit(token: "token-1", origin: origin, isMainFrame: true))
        gate.navigationStarted("second")
        gate.navigationStarted("third")
        XCTAssertFalse(gate.navigationEnded("second", committed: false))
        XCTAssertNoThrow(try gate.admit(token: "token-1", origin: origin, isMainFrame: true))
        XCTAssertTrue(gate.navigationEnded("third", committed: true))
        XCTAssertThrowsError(try gate.admit(token: "token-1", origin: origin, isMainFrame: true)) {
            XCTAssertEqual(($0 as? ConnectorError)?.code, .disconnected)
        }

        // The new document's hello may reach the app before the commit: the commit leaves it.
        _ = try gate.hello(origin: origin, isMainFrame: true)
        gate.navigationStarted("fourth")
        let next = try gate.hello(origin: "https://dapp.example", isMainFrame: true)
        XCTAssertTrue(next.replaced)
        XCTAssertFalse(gate.navigationEnded("fourth", committed: true))
        XCTAssertNoThrow(try gate.admit(token: next.token, origin: "https://dapp.example", isMainFrame: true))
        XCTAssertThrowsError(try gate.admit(token: "token-2", origin: origin, isMainFrame: true))

        // The session ended: everything is refused with its reason.
        gate.end("the wallet's page for this dApp was closed")
        for attempt in [{ _ = try gate.admit(token: next.token, origin: "https://dapp.example", isMainFrame: true) },
                        { _ = try gate.hello(origin: origin, isMainFrame: true) }] {
            XCTAssertThrowsError(try attempt()) {
                XCTAssertEqual($0 as? ConnectorError, ConnectorError(.disconnected, "the wallet's page for this dApp was closed"))
            }
        }
    }

    func testAPagesOriginIsWrittenAsTheBrowserWritesIt() {
        XCTAssertEqual(pageOrigin(scheme: "https", host: "dapp.example", port: 443), "https://dapp.example")
        XCTAssertEqual(pageOrigin(scheme: "https", host: "dapp.example", port: 0), "https://dapp.example")
        XCTAssertEqual(pageOrigin(scheme: "http", host: "127.0.0.1", port: 5173), "http://127.0.0.1:5173")
        XCTAssertEqual(pageOrigin(scheme: "http", host: "::1", port: 8080), "http://[::1]:8080")
    }

    // MARK: - approvals

    @MainActor
    func testApprovalsAreShownOneAtATimeInOrderAndALogoutRefusesThoseWaiting() async throws {
        let queue = ApprovalQueue()
        let connect = ApprovalRequest(origin: "https://dapp.example", title: "Connect", lines: ["…"])
        let balance = ApprovalRequest(origin: "https://dapp.example", title: "Balance a transaction", lines: ["…"])
        let first = Task { try await queue.ask(connect) }
        await Task.yield()
        let second = Task { try await queue.ask(balance) }
        await Task.yield()
        XCTAssertEqual(queue.head?.title, "Connect")
        XCTAssertEqual(queue.behind, 1)
        // A choice on an approval not shown is ignored.
        queue.decide(balance.id, approve: true)
        XCTAssertEqual(queue.head?.title, "Connect")
        queue.decide(connect.id, approve: false)
        let refused = try await first.value
        XCTAssertFalse(refused)
        XCTAssertEqual(queue.head?.title, "Balance a transaction")
        XCTAssertEqual(queue.behind, 0)

        // The wallet is logged out while the approval shows: it is refused `Disconnected`, and nothing shows.
        queue.clear(ConnectorError(.disconnected, "the wallet was logged out"))
        do {
            _ = try await second.value
            XCTFail("an approval cleared answered")
        } catch {
            XCTAssertEqual(error as? ConnectorError, ConnectorError(.disconnected, "the wallet was logged out"))
        }
        XCTAssertNil(queue.head)

        // A call whose task ends (its document went) takes its approval off the screen.
        let third = Task { try await queue.ask(connect) }
        await Task.yield()
        XCTAssertNotNil(queue.head)
        third.cancel()
        _ = try? await third.value
        for _ in 0..<10 where queue.head != nil { await Task.yield() }
        XCTAssertNil(queue.head)
    }

    // MARK: - turns

    @MainActor
    func testATurnOfAnEndedDocumentDoesNotFreeALaterDocumentsTurn() async throws {
        let lock = TurnLock()
        let old = try await lock.take()
        let waiting = Task { try await lock.take() }
        for _ in 0..<20 where lock.queued == 0 { await Task.yield() }
        XCTAssertEqual(lock.queued, 1)

        // The document ends while its call holds the turn: the one waiting is refused, and the turn is free.
        lock.reset(ConnectorError(.disconnected, "the page moved"))
        do {
            _ = try await waiting.value
            XCTFail("a call waiting for the turn of an ended document got it")
        } catch {
            XCTAssertEqual(error as? ConnectorError, ConnectorError(.disconnected, "the page moved"))
        }
        let later = try await lock.take()
        XCTAssertNotEqual(later, old)

        // The ended document's call ends after: it gives nothing back, and the later call keeps the turn.
        lock.give(old)
        let next = Task { try await lock.take() }
        for _ in 0..<20 where lock.queued == 0 { await Task.yield() }
        XCTAssertEqual(lock.queued, 1, "the turn is still held")
        lock.give(later)
        let handed = try await next.value
        XCTAssertEqual(handed, later)
        XCTAssertEqual(lock.queued, 0)
    }

    // MARK: - the dApps' addresses

    func testADappIsAddedAsHttpsOrAsPlainHttpForALocalAddress() {
        for good in ["https://dapp.example.org", "https://dapp.example.org:8443/app/?x=1", "http://localhost:5173", "http://127.0.0.1:4173/dapp/",
                     "http://192.168.1.20:8080", "http://10.0.0.5", "http://172.20.1.1", "http://my-mac.local:5173", "http://[::1]:8080",
                     "http://[fd00::1]/", " https://dapp.example.org "] {
            XCTAssertNil(dappAddressProblem(good), good)
        }
        XCTAssertEqual(dappAddressProblem("http://dapp.example.org"),
                       "plain http is for a local address only (this device or the local network): use https")
        XCTAssertEqual(dappAddressProblem("http://172.32.0.1"), "plain http is for a local address only (this device or the local network): use https")
        XCTAssertEqual(dappAddressProblem("ftp://dapp.example.org"), "an address starts with https:// (or http:// for a local one), not ftp://")
        XCTAssertEqual(dappAddressProblem("javascript:alert(1)"), "not an address with a scheme and a host")
        XCTAssertEqual(dappAddressProblem("https://user:secret@dapp.example.org"), "an address with a user name or a password is not taken")
        XCTAssertEqual(dappAddressProblem(""), "an address is needed")
    }

    // MARK: - getDustBalance's cap

    /// The cap is NIGHT (up to 24 billion NIGHT in Stars) times the Dust ratio (5 billion on Preprod), past 64 bits.
    func testTheCapIsADecimalProductPast64Bits() {
        XCTAssertEqual(multiplyDecimal("24000000000000000", 5_000_000_000), "120000000000000000000000000")
        XCTAssertEqual(multiplyDecimal("1", 5_000_000_000), "5000000000")
        XCTAssertEqual(multiplyDecimal("0", 5_000_000_000), "0")
        XCTAssertEqual(multiplyDecimal("123", 0), "0")
        XCTAssertEqual(multiplyDecimal("18446744073709551615", UInt64.max), "340282366920938463426481119284349108225")
        XCTAssertEqual(multiplyDecimal("12a", 2), "0")
    }

    // MARK: - Bech32m

    func testBech32mIsWrittenAsTheWalletsAddresses() throws {
        // BIP-350's vector with no data.
        XCTAssertEqual(bech32mEncode(prefix: "a", bytes: []), "a1lqfn3a")
        let keys = try WalletKeys.fromSecret(secret: "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about")
        let addresses = try keys.addresses(network: "preprod")
        XCTAssertEqual(bech32mEncode(prefix: "mn_shield-addr_preprod", bytes: [UInt8](keys.coinPublicKey() + keys.encryptionPublicKey())),
                       addresses.shielded)
        let unshielded = try XCTUnwrap(keys.unshieldedAddress())
        XCTAssertEqual(bech32mEncode(prefix: "mn_addr_preprod", bytes: [UInt8](unshielded)), addresses.unshielded)
    }
}
