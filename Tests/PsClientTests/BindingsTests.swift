// Every function the Rust library exports to Swift (`ps_client.swift`), called once with an input from UmbraDB's
// client vectors (`vendor/umbradb/test/private-sync/vectors/`), from the IPIR+SP client's vectors, or from the Rust
// repository's cross-check with the web wallet (fixed test secrets, never a real wallet's), and checked against the
// value the vector or the web wallet gives. Runs on the simulator (scripts/test.sh) and on macOS (`swift test`); needs
// no server.
import Foundation
import XCTest
@testable import PsClient

private let vectors = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("vendor/umbradb/test/private-sync/vectors")

private func vectorData(_ path: String) throws -> Data {
    try Data(contentsOf: vectors.appendingPathComponent(path))
}

private func vectorJSON(_ path: String) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: try vectorData(path)) as! [String: Any]
}

private func bytes(_ hex: Any?) -> Data {
    let text = hex as! String
    var out = Data(capacity: text.count / 2)
    var i = text.startIndex
    while i < text.endIndex {
        let j = text.index(i, offsetBy: 2)
        out.append(UInt8(text[i..<j], radix: 16)!)
        i = j
    }
    return out
}

private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

private func uint(_ data: Data) -> UInt64 { data.reversed().reduce(0) { $0 << 8 | UInt64($1) } }

/// The cross-check's values (`mobile/tests/web-wallet-reference.json` of the Rust repository), for its first secret,
/// a mnemonic made from the entropy 00 01 … 1f, and its first Zswap seed.
private enum WebWallet {
    static let mnemonic = "abandon amount liar amount expire adjust cage candy arch gather drum bullet absurd math era live bid rhythm alien crouch range attend journey unaware"
    static let zswapSeed = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
    static let walletId = "f464699622d00a2a87e9e46f"
    static let coinPublicKey = "48b8db6d4a3516b415cd97e3b0f935501b7f0d5d182ef8e5afd3cd47b07f30a1"
    static let encryptionPublicKey = "18c20e66fa91b37c57db634bf82da20e8ff0c52f3c2c3158dbbe502366bc0f9c"
    static let dustPublicKey = "c06fd7ad2700b1b0544f6e4fdede9301acc9fd4e1921cdcad68052ffe60df36b"
    static let unshieldedAddress = "756702a2cdb9f176a71cac97d364ec286607a55dd3bbc30e498e74991193b82c"
    static let preprod = WalletAddresses(shielded: "mn_shield-addr_preprod1fzudkm22x5ttg9wdjl3mp7f42qdh7r2arqh03ed060x50vrlxzs33sswvmafrvmu2ldkxjlc9k3qarlsc5hnctp3trdmu5prv67ql8q82ue3n", unshielded: "mn_addr_preprod1w4ns9gkdh8chdfcu4jtaxe8v9pnq0f2a6wauxrjf3e6fjyvnhqkqgmvxa5", dust: "mn_dust_preprod1w0qxl4adyuqtrvz5fahylhk7jvq6ej0afcvjrnw266q99llxphekkple47v")
    static let seedWalletId = "6645fb21889a8f7aa0fe2c15"
    static let coin = ShieldedCoin(nonce: bytes("0104070a0d101316191c1f2225282b2e3134373a3d404346494c4f5255585b5e"), tokenType: Data(count: 32), value: "1000000")
    static let coinCommitment = "c88c3b72fbdcb90afb97b285c0f30bbdc81468d6d00c0172c3920feb34c21de7"
    static let coinNullifier = "53ae328a9aef5e533e0927d646b2875f4439976331782836c5957628a57bf98e"
    static let initialNonce = "02070c11161b20252a2f34393e43484d52575c61666b70757a7f84898e93989d"
    static let firstNonce = "7b6f33cd077b37ce7088cb2e01260b0a430a3f7e673da4339bb32054144d7673"
    static let firstNullifier = "84443dad933c433ac43f675a7673883e153b860b0b157942695fbe890c7a5e2a"
    static let updatedValue = "1506660750000000000"
    static let successorCommitment = "8979e8ac8b17a55dcc9c8e92cfc0d25360bb4dc541ddeedd035dd26e4e751f42"
    static let successorNonce = "8d87c71d608364f7da2e56cc68a27049eb24eb3f46d12a2a22566654999b5602"
    static let successorValue = "1506660749876543211"
    static let parameters = DustParameters(nightDustRatio: 5_000_000_000, generationDecayRate: 8_267, dustGracePeriodSeconds: 10_800)
}

final class BindingsTests: XCTestCase {
    /// `PsClient`, `PsRequest.bytes`, `requestBytes`, `responseBytes`, `masksBytes`: a table of the IPIR+SP vectors.
    func testThePirClient() throws {
        let masks = try vectorData("ipir-sp-client/masks-2048x2048.bin")
        XCTAssertEqual(masks.count, Int(masksBytes(cols: 2048)))
        let client = try PsClient(rows: 2048, cols: 2048, masks: masks)
        let setups = try vectorJSON("setup-identifier/identifiers.json")["setups"] as! [[String: Any]]
        let setup = setups.first { ($0["rows"] as! Int) == 2048 }!
        XCTAssertEqual(hex(client.setupId()), setup["setupId"] as! String)
        let request = try client.request(row: 0)
        XCTAssertEqual(request.bytes().count, Int(requestBytes(rows: 2048)))
        // The vector's answer is for a request made from the vector's randomness, not this one: decoding it is refused.
        let answer = try vectorData("ipir-sp-client/answer-2048x2048-row-0.bin")
        XCTAssertEqual(answer.count, Int(responseBytes(cols: 2048)))
        XCTAssertThrowsError(try client.decode(request: request, answer: answer))
    }

    /// `WalletKeys` and its accessors, `newMnemonic`, `mnemonicIsValid`: the web wallet's keys for the test secrets.
    func testTheKeys() throws {
        XCTAssertTrue(mnemonicIsValid(mnemonic: WebWallet.mnemonic))
        XCTAssertFalse(mnemonicIsValid(mnemonic: WebWallet.mnemonic + " abandon"))
        XCTAssertThrowsError(try WalletKeys.fromMnemonic(mnemonic: "not a mnemonic"))
        let keys = try WalletKeys.fromMnemonic(mnemonic: WebWallet.mnemonic)
        XCTAssertEqual(keys.walletId(), WebWallet.walletId)
        XCTAssertEqual(hex(keys.coinPublicKey()), WebWallet.coinPublicKey)
        XCTAssertEqual(hex(keys.encryptionPublicKey()), WebWallet.encryptionPublicKey)
        XCTAssertEqual(keys.dustPublicKey().map(hex), WebWallet.dustPublicKey)
        XCTAssertEqual(keys.unshieldedAddress().map(hex), WebWallet.unshieldedAddress)
        XCTAssertTrue(keys.hasDust())
        XCTAssertEqual(try keys.addresses(network: "preprod"), WebWallet.preprod)
        let typed = try WalletKeys.fromSecret(secret: "  " + WebWallet.mnemonic.uppercased() + "\n")
        XCTAssertEqual(typed.walletId(), WebWallet.walletId)
        let seeded = try WalletKeys.fromSecret(secret: "0x" + WebWallet.zswapSeed)
        XCTAssertEqual(seeded.walletId(), WebWallet.seedWalletId)
        XCTAssertEqual(try WalletKeys.fromZswapSeed(seed: bytes(WebWallet.zswapSeed)).walletId(), WebWallet.seedWalletId)
        XCTAssertFalse(seeded.hasDust())
        XCTAssertNil(try seeded.addresses(network: "preprod").dust)
        let words = try newMnemonic()
        XCTAssertEqual(words.split(separator: " ").count, 24)
        XCTAssertTrue(mnemonicIsValid(mnemonic: words))
    }

    /// `scanEntryBytes`, `scan`, `pads`: the scan vector's file and wallet A's key (`commitments-file/`).
    func testTheScan() throws {
        XCTAssertEqual(scanEntryBytes(), 36)
        let chain = try vectorJSON("commitments-file/fixture-chain.json")
        let file = bytes((chain["heights"] as! [[String: Any]]).last!["file"])
        let wallet = (try vectorJSON("commitments-file/scan.json")["wallets"] as! [[String: Any]])[0]
        let keys = try WalletKeys.fromZswapSeed(seed: bytes(wallet["stream"]))
        XCTAssertEqual(try scan(entries: file, keys: keys), (wallet["matches"] as! [Int]).map(UInt32.init))
        let firstPads = try pads(point: file.prefix(32), keys: keys)
        XCTAssertEqual(firstPads?.count, 192)
        XCTAssertEqual(firstPads.map { hex($0.prefix(32)) }, (wallet["pads"] as! [Any])[0] as? String)
        // An all-zero point is not one the ledger accepts: no pads.
        XCTAssertNil(try pads(point: Data(count: 32), keys: keys))
    }

    /// `coinCommitment`, `coinNullifier`: a read record's coin (`read-record/`) and the cross-check's coin.
    func testTheShieldedFunctions() throws {
        let wallet = (try vectorJSON("read-record/decrypt.json")["wallets"] as! [[String: Any]])[0]
        let output = (wallet["outputs"] as! [[String: Any]])[0]
        let coinJSON = output["coin"] as! [String: Any]
        let coin = ShieldedCoin(nonce: bytes(coinJSON["nonce"]), tokenType: bytes(coinJSON["type"]), value: "\(coinJSON["value"]!)")
        XCTAssertEqual(hex(try coinCommitment(coin: coin, coinPublicKey: bytes(wallet["coinPublicKey"]))), output["commitment"] as! String)
        let keys = try WalletKeys.fromMnemonic(mnemonic: WebWallet.mnemonic)
        XCTAssertEqual(hex(try coinCommitment(coin: WebWallet.coin, coinPublicKey: keys.coinPublicKey())), WebWallet.coinCommitment)
        XCTAssertEqual(hex(try coinNullifier(coin: WebWallet.coin, keys: keys)), WebWallet.coinNullifier)
    }

    /// `dustFirstNonce`, `dustCommitment`, `dustGenerationValue`: a real first coin (`first-coins/records.json`);
    /// `dustNullifier`, `updatedValue`, `successorDustUtxo`: the cross-check's Night output and Dust key.
    func testTheDustFunctions() throws {
        let first = (try vectorJSON("first-coins/records.json")["firstCoins"] as! [[String: Any]])[0]
        let owner = bytes(first["owner"])
        let record = bytes(first["record"])
        let initialNonce = record.prefix(32)
        let nonce = try dustFirstNonce(backingNight: initialNonce, owner: owner)
        XCTAssertEqual(hex(nonce), first["nonce"] as! String)
        let epoch: UInt64 = 946_684_800
        let spent = uint(record.subdata(in: 60..<64))
        let coin = QualifiedDustOutput(
            initialValue: "\(uint(record.subdata(in: 32..<44)))", owner: owner, nonce: nonce, seq: 0,
            ctime: uint(record.subdata(in: 44..<48)) + epoch, backingNight: initialNonce, mtIndex: uint(record.subdata(in: 48..<52)))
        XCTAssertEqual(hex(try dustCommitment(output: coin)), first["commitment"] as! String)
        let generation = DustGenerationInfo(
            value: "\(uint(record.subdata(in: 52..<60)))", owner: owner, nonce: initialNonce, dtime: spent == 0xffff_ffff ? nil : spent + epoch)
        XCTAssertEqual(hex(try dustGenerationValue(generationInfo: generation)), first["generationLeaf"] as! String)

        let keys = try WalletKeys.fromMnemonic(mnemonic: WebWallet.mnemonic)
        let mine = keys.dustPublicKey()!
        let backing = bytes(WebWallet.initialNonce)
        let firstNonce = try dustFirstNonce(backingNight: backing, owner: mine)
        XCTAssertEqual(hex(firstNonce), WebWallet.firstNonce)
        let output = QualifiedDustOutput(initialValue: "0", owner: mine, nonce: firstNonce, seq: 0, ctime: 1_790_000_000, backingNight: backing, mtIndex: 7)
        XCTAssertEqual(hex(try dustNullifier(output: output, keys: keys)), WebWallet.firstNullifier)
        let night = DustGenerationInfo(value: "2025000000", owner: mine, nonce: backing, dtime: nil)
        XCTAssertEqual(
            try updatedValue(ctime: 1_790_000_000, initialValue: "0", generationInfo: night, now: 1_790_090_000, dustParameters: WebWallet.parameters),
            WebWallet.updatedValue)
        let next = try successorDustUtxo(
            output: output, now: 1_790_090_000, subtractFee: "123456789", newCommitmentIndex: 9, generationInfo: night, keys: keys,
            dustParameters: WebWallet.parameters)
        XCTAssertEqual(next.seq, 1)
        XCTAssertEqual(next.mtIndex, 9)
        XCTAssertEqual(next.initialValue, WebWallet.successorValue)
        XCTAssertEqual(hex(next.nonce), WebWallet.successorNonce)
        XCTAssertEqual(hex(try dustCommitment(output: next)), WebWallet.successorCommitment)
        XCTAssertThrowsError(try dustNullifier(output: output, keys: try WalletKeys.fromZswapSeed(seed: bytes(WebWallet.zswapSeed))))
    }

    /// `treeLeaf`, `treeNode`: Mainnet's Zswap path of a position in a full group (`merkle-path/full-group.json`), from
    /// its stored value to the tree's root.
    func testTheTreeHashes() throws {
        let vector = try vectorJSON("merkle-path/full-group.json")
        let given = vector["given"] as! [String: Any]
        let computed = vector["computed"] as! [String: Any]
        let slot = computed["slot"] as! Int
        let record = bytes(given["record"])
        var node = try treeLeaf(value: record.subdata(in: 32 * slot..<32 * slot + 32))
        XCTAssertEqual(hex(node), computed["leaf"] as! String)
        for (sibling, left) in zip(computed["siblings"] as! [String], computed["goesLeft"] as! [Bool]) {
            node = try left ? treeNode(left: node, right: bytes(sibling)) : treeNode(left: bytes(sibling), right: node)
        }
        XCTAssertEqual(hex(node), given["root"] as! String)
    }
}
