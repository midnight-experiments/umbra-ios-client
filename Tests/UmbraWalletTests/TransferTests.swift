// The Swift side of a transfer against the web wallet's own answers (`Fixtures/transfer-web-wallet.json`, written by
// `scripts/transfer-web-wallet.mts` from the web wallet's functions over a synthetic chain of made-up keys):
//
// - the coin choice (`chooseCoins`) and the pool of Dust chains that can pay a fee (`feeChains`), case for case;
// - for each transfer, what `transferInputs` gathers from the wallet's last sync (the coins chosen, their paths and
//   root, the chains that can pay, each one's coin, Night record, paths and roots, the parameters, the time) equal field
//   by field to what the web wallet's `draftTransfer` took, and the review of the Rust library's `draftTransfer` equal to
//   the web wallet's in every figure the ledger's randomness does not move, the fee within 0.1 %; a refusal in the same
//   words;
// - the fee cases: the shared table of the Dust coin choice (`Fixtures/fee-cases.json`, spec 00105, F1) made from the
//   wallet's own chains, where the library takes the same chains as the web wallet, in the same order, each paying the
//   same share (the last the rest of a fee within 0.1 %), in as many passes, or refuses for the same reason;
// - the holder of the unproved transaction gives its bytes only inside a closure and drops them when cleared;
// - the refusals of `coinPath`, `dustFee` and `transferInputs`.
//
// With `UMBRA_TRANSFER_RUNS=<folder>`, each drafted transaction (the made-up wallet's, so public) is written there as
// `swift-case-<n>.unproven.bin` with `swift-reviews.json`, for `scripts/prove-transfer.mts` to prove and verify.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

final class TransferTests: XCTestCase {
    private static func fixtureURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
    }

    private static let fixture: JSONValue = {
        try! JSON.value(String(decoding: try! Data(contentsOf: fixtureURL("transfer-web-wallet.json")), as: UTF8.self))
    }()

    /// A coin of a choice's vector.
    private struct Coin: ValuedCoin {
        let position: Int
        let value: String
    }

    /// The synthetic wallet's last sync, as the fixture holds it.
    private struct Synthetic {
        let keys: WalletKeys
        let shielded: ShieldedWallet
        let dust: DustWallet
        let parameters: JSONValue
        let network: String
        let now: UInt64
    }

    private static func hex(_ value: JSONValue?) throws -> [UInt8] {
        guard let text = value?.string else { throw WalletError("not hex: \(String(describing: value))") }
        return try Bytes.fromHex(text)
    }

    private static func dustCoin(_ j: JSONValue) throws -> DustCoin {
        DustCoin(initialValue: j["initialValue"]!.string!, nonce: Data(try hex(j["nonce"])), seq: UInt32(j["seq"]!.int!), ctime: UInt64(j["ctime"]!.int!),
                 backingNight: j["backingNight"]!.string!, mtIndex: j["mtIndex"]!.int!)
    }

    private static func chain(_ j: JSONValue) throws -> DustChain {
        DustChain(index: j["index"]!.int!, record: Data(try hex(j["record"])), first: try dustCoin(j["first"]!), last: try dustCoin(j["last"]!),
                  steps: j["steps"]!.int!, status: DustChainStatus(rawValue: j["status"]!.string!)!,
                  commitmentPathHeight: j["commitmentPathHeight"]?.int, generationPathHeight: j["generationPathHeight"]?.int,
                  commitmentPath: try j["commitmentPath"]?.array.map { try $0.map { Data(try hex($0)) } },
                  generationPath: try j["generationPath"]?.array.map { try $0.map { Data(try hex($0)) } }, sentIn: j["sentIn"]?.string)
    }

    private static func dustManifest(_ m: JSONValue) -> Manifest {
        let p = m["parameters"]!
        return Manifest(module: .dust, format: manifestFormat, genesis: m["genesis"]!.string!, height: m["height"]!.int!, blockHash: String(repeating: "0", count: 64),
                        blockTime: m["blockTime"]!.string!, oldestHeight: m["height"]!.int!, globalTtl: 0, eraFirstHeight: m["eraFirstHeight"]!.int!,
                        parameters: UmbraClient.DustParameters(nightDustRatio: UInt64(p["nightDustRatio"]!.string!)!,
                                                               generationDecayRate: UInt64(p["generationDecayRate"]!.string!)!,
                                                               dustGracePeriodSeconds: UInt64(p["dustGracePeriodSeconds"]!.string!)!),
                        profile: .ipirSp1, names: ["paths": NameEntry(root: m["names"]!["paths"]!["root"]!.string!, etag: ""),
                                                   "generation-paths": NameEntry(root: m["names"]!["generation-paths"]!["root"]!.string!, etag: "")])
    }

    private static func walletHalves() throws -> (ShieldedWallet, DustWallet) {
        let storage = MemoryStorage()
        let stateFile = try WalletStateFile(storage: storage, key: "test/wallet.plist")
        return (ShieldedWallet(storage: storage, prefix: "test/shielded", stateFile: stateFile),
                DustWallet(storage: storage, prefix: "test/dust", stateFile: stateFile))
    }

    private static func synthetic() throws -> Synthetic {
        let f = fixture
        let s = f["sync"]!["shielded"]!
        let m = s["manifest"]!
        let (shielded, dust) = try walletHalves()
        shielded.state.genesis = m["genesis"]!.string!
        shielded.state.manifest = Manifest(
            module: .shielded, format: manifestFormat, genesis: m["genesis"]!.string!, height: m["height"]!.int!, blockHash: String(repeating: "0", count: 64),
            blockTime: m["blockTime"]!.string!, oldestHeight: m["height"]!.int!, globalTtl: 0, eraFirstHeight: nil, parameters: nil, profile: .ipirSp1,
            names: ["commitments": NameEntry(entries: m["names"]!["commitments"]!["entries"]!.int!, etag: ""),
                    "paths": NameEntry(root: m["names"]!["paths"]!["root"]!.string!, openRoot: m["names"]!["paths"]!["openRoot"]!.string!, etag: "")])
        for g in s["groups"]!.array! {
            shielded.groups[g["group"]!.int!] = GroupRecord(record: Data(try hex(g["record"])), full: g["full"]!.bool!, height: g["height"]!.int!)
        }
        shielded.roots = try hex(s["roots"])
        shielded.state.coins = s["coins"]!.array!.map { c in
            WalletCoin(position: c["position"]!.int!, commitment: c["commitment"]!.string!, nonce: c["nonce"]!.string!, type: c["type"]!.string!,
                       value: c["value"]!.string!, nullifier: c["nullifier"]!.string!, foundAt: c["foundAt"]!.int!, spentEntries: [], spend: nil,
                       cleanReads: [], pathHeight: c["pathHeight"]!.int!, sentIn: nil)
        }
        let d = f["sync"]!["dust"]!
        dust.state.genesis = d["manifest"]!["genesis"]!.string!
        dust.state.eraFirstHeight = d["manifest"]!["eraFirstHeight"]!.int!
        dust.state.manifest = dustManifest(d["manifest"]!)
        dust.state.chains = try d["chains"]!.array!.map(chain)
        return Synthetic(keys: try keysFromSecret(f["secret"]!.string!), shielded: shielded, dust: dust, parameters: f["sync"]!["parameters"]!,
                         network: f["network"]!.string!, now: UInt64(f["now"]!.int!))
    }

    /// Every leaf of `a` and `b`, compared by key, whatever the order of an object's keys; the differences as text.
    private func differences(_ path: String, _ a: JSONValue?, _ b: JSONValue?) -> [String] {
        switch (a, b) {
        case let (.object(x)?, .object(y)?):
            let keys = Set(x.map(\.0) + y.map(\.0))
            return keys.sorted().flatMap { differences("\(path).\($0)", a?[$0], b?[$0]) }
        case let (.array(x)?, .array(y)?):
            if x.count != y.count { return ["\(path): \(x.count) items, the web wallet's \(y.count)"] }
            return zip(x, y).enumerated().flatMap { differences("\(path)[\($0.offset)]", $0.element.0, $0.element.1) }
        default:
            return a == b ? [] : ["\(path): \(a?.compactText ?? "absent"), the web wallet's \(b?.compactText ?? "absent")"]
        }
    }

    /// A refusal's message alone, whichever side refused.
    private func message(_ error: Error) -> String {
        switch error {
        case let e as WalletError: return e.message
        case let PsError.Failed(reason): return reason
        case let e as Failure: return e.message
        case let e as RangeError: return e.message
        default: return "\(error)"
        }
    }

    // MARK: - The choices

    /// The coins that pay an amount: the smallest that holds it, or the largest first; equal values by position; the
    /// refusals in the web wallet's words.
    func testChoosesCoinsAsTheWebWallet() throws {
        let choices = Self.fixture["choices"]!.array!
        XCTAssertEqual(choices.count, 20)
        for c in choices {
            let coins = c["coins"]!.array!.map { Coin(position: $0["position"]!.int!, value: $0["value"]!.string!) }
            let amount = c["amount"]!.string!
            let what = "\(c["name"]!.string!), amount \(amount)"
            do {
                let chosen = try chooseCoins(coins, amount: amount).map(\.position)
                XCTAssertEqual(chosen, c["chosen"]?.array?.map { $0.int! }, what)
            } catch {
                XCTAssertEqual(message(error), c["error"]?.string, what)
            }
        }
    }

    /// The chains that can pay, the pool the library chooses among: in ascending generation index, those worth 0
    /// included; the others left out for the web wallet's reasons (waiting, paying a transfer already sent, paths of
    /// another height or missing, a coin made after the block).
    func testGathersTheFeePoolAsTheWebWallet() throws {
        let s = try Self.synthetic()
        let manifest = Self.fixture["sync"]!["dust"]!["manifest"]!
        for set in Self.fixture["fees"]!.array! {
            let (_, dust) = try Self.walletHalves()
            dust.state.manifest = Self.dustManifest(manifest)
            dust.state.chains = try set["chains"]!.array!.map(Self.chain)
            let pool = try feeChains(keys: s.keys, wallet: dust)
            let expected = set["pool"]!.array!
            XCTAssertEqual(pool.map(\.chain.index), expected.map { $0["index"]!.int! }, set["name"]!.string!)
            XCTAssertEqual(pool.map(\.value), expected.map { $0["value"]!.string! }, set["name"]!.string!)
            XCTAssertEqual(pool.map(\.ctime), expected.map { UInt64($0["ctime"]!.int!) }, set["name"]!.string!)
            XCTAssertEqual(pool.map(\.height), expected.map { $0["height"]!.int! }, set["name"]!.string!)
        }
    }

    /// The chains that pay a fee, as the library's draft and the web wallet's review name them: the same chains in the
    /// same order, each but the last paying the same share (its whole value), the shares adding up to the fee.
    private func sharesAgree(_ review: TransferReview, _ web: JSONValue, _ name: String) {
        let ours = review.feeChains, theirs = web["feeChains"]!.array!
        XCTAssertEqual(ours.map { Int($0.chain) }, theirs.map { $0["chain"]!.int! }, "\(name): the chains that pay")
        XCTAssertEqual(ours.dropLast().map(\.pays), theirs.dropLast().map { $0["pays"]!.string! }, "\(name): the shares taken whole")
        let sum = ours.reduce(Decimal(0)) { $0 + Decimal(string: $1.pays)! }
        XCTAssertEqual(sum, Decimal(string: review.fee)!, "\(name): the shares add up to the fee")
        XCTAssertEqual(Int(review.feeRounds), web["feeRounds"]!.int!, "\(name): the passes")
    }

    /// The shared table's cases of the Dust coin choice, made from the wallet's own chains: the library takes the
    /// web wallet's chains, in its order, with its shares and passes, or refuses for its reason. Its own words: a pool
    /// the passes run through ("exhausted"), a pool left with chains worth 0 ("declined"); with no chain at all, the
    /// wallet's guard, in the web wallet's words. And the outcome is the table's: the coins it names, its passes.
    func testChoosesTheFeeCoinAsTheWebWallet() throws {
        let s = try Self.synthetic()
        let table = try JSON.value(String(decoding: try Data(contentsOf: Self.fixtureURL("fee-cases.json")), as: UTF8.self))["cases"]!.array!
        let cases = Self.fixture["feeCases"]!.array!
        XCTAssertEqual(cases.count, 11)
        XCTAssertEqual(table.count, 12, "the one case not made: the cost of each spend leaving two coins short")
        let request = TransferRequest(tokenType: Data(try Self.hex(cases[0]["inputs"]!["request"]!["type"])), amount: "400000",
                                      to: cases[0]["inputs"]!["request"]!["to"]!.string!)
        for c in cases {
            let name = c["name"]!.string!
            let expected = table.first { $0["name"]?.string == name }!["expected"]!
            let ids = Dictionary(uniqueKeysWithValues: c["ids"]!.members!.map { ($0.1.int!, $0.0) })
            let (_, dust) = try Self.walletHalves()
            dust.state.genesis = s.dust.state.genesis
            dust.state.eraFirstHeight = s.dust.state.eraFirstHeight
            dust.state.manifest = Self.dustManifest(c["manifest"]!)
            dust.state.chains = try c["chains"]!.array!.map(Self.chain)
            XCTAssertEqual(try feeChains(keys: s.keys, wallet: dust).map(\.chain.index), c["pool"]!.array!.map { $0["index"]!.int! }, name)
            do {
                let inputs = try transferInputs(keys: s.keys, shielded: s.shielded, dust: dust, network: s.network, parameters: s.parameters,
                                                request: request, now: s.now)
                // A refusal's inputs are the request alone: the web wallet keeps none past it.
                if c["error"]?.string == nil { XCTAssertEqual(differences("inputs", inputs.json, c["inputs"]), [], name) }
                let drafted = try draftTransfer(keys: s.keys, inputs: inputs)
                defer { drafted.clear() }
                guard let web = c["review"], c["error"]?.string == nil else {
                    XCTFail("\(name): drafted, where the web wallet refused: \(c["error"]?.string ?? "")")
                    continue
                }
                sharesAgree(drafted.review, web, name)
                let fee = Double(drafted.review.fee)!, webFee = Double(web["fee"]!.string!)!
                XCTAssertLessThanOrEqual(abs(fee - webFee) / webFee, 0.001, "\(name): the fee \(drafted.review.fee), the web wallet's \(web["fee"]!.string!)")
                XCTAssertEqual(drafted.review.feeChains.map { ids[Int($0.chain)] }, expected["taken"]!.array!.map { $0["id"]!.string! }, "\(name): the table's coins")
                XCTAssertEqual(Int(drafted.review.feeRounds), expected["passes"]!.int!, "\(name): the table's passes")
                print("FEE-CASE \(name): chains \(drafted.review.feeChains.map { "\($0.chain) pays \($0.pays)" }.joined(separator: ", ")); "
                      + "fee \(drafted.review.fee) (the web wallet's \(web["fee"]!.string!)), passes \(drafted.review.feeRounds)")
            } catch {
                let words = message(error)
                guard let refused = c["error"]?.string else {
                    XCTFail("\(name): refused, where the web wallet drafted: \(words)")
                    continue
                }
                XCTAssertEqual(expected["ok"]?.bool, false, name)
                switch c["reason"]?.string {
                case "exhausted":
                    XCTAssertTrue(words.hasPrefix("the Dust chains that can pay now do not cover the fee: "), "\(name): \(words)")
                case "declined":
                    XCTAssertTrue(words.hasPrefix("the Dust chains that can pay now do not cover the fee of at least ") && words.hasSuffix("are worth 0 at the declared time"),
                                  "\(name): \(words)")
                default:
                    XCTAssertEqual(words, refused, name)
                }
                XCTAssertEqual(c["reason"]?.string ?? "exhausted", expected["reason"]!.string!, name)
                print("FEE-CASE \(name): refused: \(words)")
            }
        }
    }

    // MARK: - The transfers

    /// For each transfer of the fixture: the inputs equal the web wallet's field by field; the review equal in every
    /// figure the randomness does not move, the fee within 0.1 %; a refusal in the same words.
    func testTransferInputsAndReviewEqualTheWebWallets() throws {
        let s = try Self.synthetic()
        let runs = ProcessInfo.processInfo.environment["UMBRA_TRANSFER_RUNS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let runs { try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true) }
        var reviews: [JSONValue] = []
        var largestGap = 0.0
        let transfers = Self.fixture["transfers"]!.array!
        XCTAssertEqual(transfers.count, 9)
        for (i, t) in transfers.enumerated() {
            let name = "case \(i) (\(t["name"]!.string!))"
            let r = t["inputs"]!["request"]!
            let request = TransferRequest(tokenType: Data(try Self.hex(r["type"])), amount: r["amount"]!.string!, to: r["to"]!.string!)
            do {
                let inputs = try transferInputs(keys: s.keys, shielded: s.shielded, dust: s.dust, network: s.network, parameters: s.parameters,
                                                request: request, now: s.now)
                XCTAssertEqual(Bytes.hex(inputs.ledgerParameters), Self.fixture["ledgerParameters"]!.string!, name)
                let drafted = try draftTransfer(keys: s.keys, inputs: inputs)
                defer { drafted.clear() }
                if let expected = t["error"]?.string {
                    XCTFail("\(name): drafted, where the web wallet refused: \(expected)")
                    continue
                }
                XCTAssertEqual(differences("inputs", inputs.json, t["inputs"]), [], name)
                let review = drafted.review.json
                let web = t["review"]!
                XCTAssertEqual(review.keys, ["tokenType", "amount", "to", "inputs", "paymentCommitment", "change", "changeCommitment", "rootHeight",
                                                          "root", "fee", "feeRounds", "feeChains", "dustHeight", "dustTime", "goodUntil", "ttl"], name)
                for key in ["tokenType", "amount", "to", "inputs", "change", "rootHeight", "root", "dustHeight", "dustTime", "goodUntil", "ttl"] {
                    XCTAssertEqual(differences("review.\(key)", review[key], web[key]), [], name)
                }
                sharesAgree(drafted.review, web, name)
                let fee = Double(drafted.review.fee)!, webFee = Double(web["fee"]!.string!)!
                let gap = abs(fee - webFee) / webFee
                largestGap = max(largestGap, gap)
                XCTAssertLessThanOrEqual(gap, 0.001, "\(name): the fee \(drafted.review.fee), the web wallet's \(web["fee"]!.string!)")
                XCTAssertEqual(drafted.review.changeCommitment == nil, drafted.review.change == nil, name)
                XCTAssertTrue(drafted.held)
                print("TRANSFER-CASE \(i) \(t["name"]!.string!): \(inputs.coins.count) coin(s), fee \(drafted.review.fee) (the web wallet's "
                      + "\(web["fee"]!.string!), \(String(format: "%.4f", gap * 100)) %), passes \(drafted.review.feeRounds) (\(web["feeRounds"]!.int!)), "
                      + "\(drafted.size) bytes (\(t["transactionBytes"]!.int!))")
                if let runs {
                    try drafted.withTransaction { try $0.write(to: runs.appendingPathComponent("swift-case-\(i).unproven.bin")) }
                    reviews.append(.object([("case", .number(JSONNumber(i))), ("name", t["name"]!), ("review", review), ("inputs", inputs.json)]))
                }
            } catch {
                XCTAssertEqual(message(error), t["error"]?.string, name)
            }
        }
        print("TRANSFER-FEE the largest gap with the web wallet's fee: \(String(format: "%.4f", largestGap * 100)) %")
        if let runs {
            let json = JSONValue.object([("about", .string("The made-up wallet's transfers drafted by TransferTests (public: made-up keys)")),
                                         ("tblock", Self.fixture["tblock"]!), ("cases", .array(reviews))])
            try Data((json.indentedText(spaces: 1) + "\n").utf8).write(to: runs.appendingPathComponent("swift-reviews.json"))
        }
    }

    /// The unproved transaction is reached only inside `withTransaction`, and is gone once cleared; its size stays.
    func testTheUnprovedTransactionIsHeldForTheProverOnly() throws {
        let s = try Self.synthetic()
        let t = Self.fixture["transfers"]![0]!
        let r = t["inputs"]!["request"]!
        let request = TransferRequest(tokenType: Data(try Self.hex(r["type"])), amount: r["amount"]!.string!, to: r["to"]!.string!)
        let drafted = try draftTransfer(keys: s.keys, inputs: try transferInputs(keys: s.keys, shielded: s.shielded, dust: s.dust, network: s.network,
                                                                                parameters: s.parameters, request: request, now: s.now))
        let tag = Array("midnight:transaction[".utf8)
        XCTAssertEqual(try drafted.withTransaction { Array($0.prefix(tag.count)) }, tag)
        XCTAssertEqual(try drafted.withTransaction { $0.count }, drafted.size)
        XCTAssertTrue(drafted.held)
        drafted.clear()
        XCTAssertFalse(drafted.held)
        XCTAssertThrowsError(try drafted.withTransaction { _ in () })
        XCTAssertGreaterThan(drafted.size, 2000)
        // Two drafts of the same transfer differ: the system's randomness.
        let again = try draftTransfer(keys: s.keys, inputs: try transferInputs(keys: s.keys, shielded: s.shielded, dust: s.dust, network: s.network,
                                                                              parameters: s.parameters, request: request, now: s.now))
        XCTAssertNotEqual(again.review.paymentCommitment, drafted.review.paymentCommitment)
    }

    // MARK: - The refusals

    func testRefusesWhatTheWebWalletRefuses() throws {
        let s = try Self.synthetic()
        let t = Self.fixture["transfers"]![1]!
        let r = t["inputs"]!["request"]!
        let request = TransferRequest(tokenType: Data(try Self.hex(r["type"])), amount: r["amount"]!.string!, to: r["to"]!.string!)
        func refusal(shielded: ShieldedWallet? = nil, dust: DustWallet?? = nil, parameters: JSONValue?? = nil, now: UInt64? = nil) -> String? {
            do {
                _ = try transferInputs(keys: s.keys, shielded: shielded ?? s.shielded, dust: dust ?? s.dust, network: s.network,
                                       parameters: parameters ?? s.parameters, request: request, now: now ?? s.now)
                return nil
            } catch {
                return message(error)
            }
        }
        XCTAssertNil(refusal())
        XCTAssertEqual(refusal(parameters: .some(nil)), "the server gave no ledger parameters: the fee cannot be priced")
        XCTAssertEqual(refusal(dust: .some(nil)), "the wallet has no Dust key: it cannot pay a fee")
        let (blank, blankDust) = try Self.walletHalves()
        XCTAssertEqual(refusal(shielded: blank), "the wallet has not synced yet")
        XCTAssertEqual(refusal(dust: blankDust), "the wallet has not synced yet")

        // The Dust paths too old for the chain: less than a minute left of the grace period.
        let goodUntil = UInt64(try millisecondsOf(iso: s.dust.state.manifest!.blockTime) / 1000) + s.dust.state.manifest!.parameters!.dustGracePeriodSeconds
        XCTAssertNil(refusal(now: goodUntil - 60))
        XCTAssertEqual(refusal(now: goodUntil - 59),
                       "the Dust paths are of \(isoString(milliseconds: Int64(goodUntil - s.dust.state.manifest!.parameters!.dustGracePeriodSeconds) * 1000)), "
                       + "too old for the chain to take a spend dated then: sync again")

        // No chain can pay: waiting, or paying a transfer already sent.
        let chains = s.dust.state.chains
        s.dust.state.chains = chains.map { var c = $0; c.sentIn = "ab"; return c }
        XCTAssertEqual(refusal(), "no Dust coin of this wallet can pay a fee now: it holds none, or each pays a transfer already sent")
        s.dust.state.chains = chains

        // A coin's path: its group unread, read while filling at another height, a slot that is not the coin's, a record
        // that does not hash to the group's root.
        let coin = s.shielded.state.coins.first { $0.type == r["type"]!.string! && $0.value == "500000" }!
        let held = s.shielded.groups[0]!
        s.shielded.groups[0] = nil
        XCTAssertEqual(refusal(), "the wallet has not read the group of position \(coin.position) yet: sync again")
        XCTAssertThrowsError(try coinPath(s.shielded, coin))
        s.shielded.groups[0] = GroupRecord(record: held.record, full: false, height: held.height - 1)
        XCTAssertEqual(refusal(), "the group of position \(coin.position) was read while filling, at height \(held.height - 1): sync again")
        var record = [UInt8](held.record)
        record[coin.position * 32] ^= 1
        s.shielded.groups[0] = GroupRecord(record: Data(record), full: false, height: held.height)
        XCTAssertEqual(refusal(), "the group's slot does not hold the coin's commitment")
        record = [UInt8](held.record)
        record[(coin.position == 0 ? 1 : 0) * 32] ^= 1
        s.shielded.groups[0] = GroupRecord(record: Data(record), full: false, height: held.height)
        XCTAssertEqual(refusal(), "group 0's record does not hash to its published root")
        s.shielded.groups[0] = held
        XCTAssertNil(refusal())

        // A coin whose fields do not give its commitment.
        let coins = s.shielded.state.coins
        s.shielded.state.coins = coins.map {
            $0.position != coin.position ? $0 : WalletCoin(position: $0.position, commitment: $0.commitment, nonce: String(repeating: "0", count: 64), type: $0.type,
                                                           value: $0.value, nullifier: $0.nullifier, foundAt: $0.foundAt, spentEntries: [], spend: nil,
                                                           cleanReads: [], pathHeight: $0.pathHeight, sentIn: nil)
        }
        XCTAssertEqual(refusal(), "the coin at position \(coin.position) does not give its commitment")
        s.shielded.state.coins = coins

        // A chain whose paths were not read: `dustFee` refuses it.
        var unread = chains[0]
        unread.generationPath = nil
        let from = try feeChains(keys: s.keys, wallet: s.dust)[0]
        XCTAssertThrowsError(try dustFee(keys: s.keys, wallet: s.dust, from: FeeChain(chain: unread, value: from.value, ctime: from.ctime, height: from.height))) {
            XCTAssertEqual(self.message($0), "the chain's paths were not read: sync again")
        }
    }
}
