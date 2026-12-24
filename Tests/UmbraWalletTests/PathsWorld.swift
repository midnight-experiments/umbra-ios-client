// A stand-in UmbraDB server whose PIR tables answer real records, for the syncs a spend runs before its draft (spec
// 00105, Decision 8). The shielded commitment tree, the Dust commitment tree and the generation tree are built with the
// ledger's hash (`RustTreeHash`), with the wallet's own coins and Night records in them; a call to `paths`,
// `generation-paths`, `first-coins` or `commitments` gives each request the cells of its row. The PIR client is a plain
// one (`PlainPirTable`): a request carries its row in the clear and an answer its cells, so the stand-in serves what a
// real server's tables hold without the protocol's keys. Files, manifests and masks are served as the core serves them,
// at each height the world was frozen at. Ported from the web wallet's `test/paths-world.ts`; a coin the wallet's scan
// finds (`receive`) is this port's own, for the case of B3.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// A table's PIR client replaced by a plain one: a request is its row as 4 bytes little-endian, in a request's length,
/// and an answer's cells follow its header, whose first 4 bytes name the row answered. The web wallet's `plainIpir`. As
/// with the real client, an answer is decoded with the state of its own request: one decoded with another's is refused.
struct PlainPirTable: PirTable {
    let rows: Int
    let cols: Int

    /// What a request keeps for its answer: its row.
    final class Asked {
        let row: Int
        init(row: Int) { self.row = row }
    }

    func request(row: Int) throws -> (bytes: Data, state: AnyObject) {
        var bytes = Data(count: try Profile.ipirSp1.requestBytes(rows: rows))
        for i in 0..<4 { bytes[i] = UInt8(truncatingIfNeeded: row >> (8 * i)) }
        return (bytes, Asked(row: row))
    }

    func decode(_ state: AnyObject, answer: Data) throws -> Data {
        guard let asked = state as? Asked else { throw WalletError("not a request of this table") }
        let row = (0..<4).reduce(0) { $0 | Int(answer[answer.startIndex + $1]) << (8 * $1) }
        if row != asked.row { throw WalletError("the answer to row \(row) decoded with the request of row \(asked.row)") }
        let start = answer.startIndex + Profile.ipirSp1.headerBytes + Profile.ipirSp1.answerDigestBytes
        return answer.subdata(in: start..<(start + 2 * cols))
    }
}

let plainPirTables: PirTables = { rows, cols, _ in PlainPirTable(rows: rows, cols: cols) }

/// The stand-in server, frozen at the heights a test moves it to. Every request is answered from the last height frozen
/// at or below the one it names; the latest routes and `X-Umbra-Height` give the served height.
final class PathsWorld: HTTPTransport, @unchecked Sendable {
    /// A shielded coin of the wallet, at its position in the commitment tree.
    struct Coin {
        let position: Int
        let value: UInt64
    }

    /// A Dust chain of the wallet: its first coin at `position` of the Dust commitment tree, its Night record at `index`.
    struct Chain {
        let index: Int
        let position: Int
        /// Stars.
        let nightValue: UInt64
        /// Seconds since 1970; nil while the Night is unspent.
        var spentTime: UInt64?
    }

    struct Shape {
        var height: Int
        var coins: [Coin]
        /// The shielded tree's size: past the last coin.
        var shieldedSize: Int
        var chains: [Chain]
        /// The Dust commitment tree's size.
        var dustSize: Int
        /// First coins in the map, the wallet's among them: the generation tree's size.
        var firstCoins: Int
        /// Tables of `generation-paths`: a call reads ⌈32 / tables⌉ rows of each.
        var generationTables = 1
        /// Tables of Dust's `paths`, as `generationTables`.
        var dustTables = 1
    }

    /// A call the stand-in answered: the module's area, the height, the name, the requests of the call, the status.
    struct Query: Equatable {
        let area: String
        let height: Int
        let name: String
        let requests: Int
        let status: Int
    }

    /// An output the wallet's scan finds: its entry of `file/commitments`, its read record, its commitment.
    private struct Output {
        let entry: [UInt8]
        let record: [UInt8]
        let commitment: [UInt8]
    }

    private struct ModuleAt {
        let files: [String: [UInt8]]
        let etags: [String: String]
        let manifest: Manifest
        /// Each PIR name's records by key (a key not listed holds zeros), and the keys of each `table/row`.
        let records: [String: [Int: [UInt8]]]
        let rows: [String: [String: [Int]]]
    }

    private struct Snapshot {
        let shielded: ModuleAt
        let dust: ModuleAt
    }

    private struct Tree {
        let records: [Int: [UInt8]]
        let closedRoots: [UInt8]
        let openRoot: [UInt8]
        let root: [UInt8]
    }

    static let genesis = String(repeating: "c3", count: 32)
    static let era = 50
    /// A shielded token type.
    static let token = "a5c902be8fff1a0c3f10a926b24c3eaa8a93215535915b5af47d2c6a59febab5"
    /// Mainnet's Dust parameters, as its manifest gives them.
    static let dustParameters = UmbraClient.DustParameters(nightDustRatio: 5_000_000_000, generationDecayRate: 8267, dustGracePeriodSeconds: 10800)
    static let day: UInt64 = 86_400
    /// Real ciphertext entries of the fixture chain's commitments file, repeated: what a wallet scans, never its own.
    static let fixtureEntries: [UInt8] = try! hexBytes(try! vectorJSON("commitments-file/fixture-chain.json")["heights"]!.array![7]["file"])
    /// The synthetic chain's network: its ledger parameters, its recipient and its dApp's deploy are of it.
    static let network = SentTransferTests.fixture["network"]!.string!
    /// A shielded address of that network, to send to.
    static let recipient = SentTransferTests.fixture["recipient"]!.string!

    let keys: WalletKeys
    let owner: [UInt8]
    /// Every height's block time, seconds since 1970: now.
    let time = UInt64(Date().timeIntervalSince1970)
    private let lock = NSRecursiveLock()
    private var parametersNow = SentTransferTests.fixture["sync"]!["parameters"]!.compactText
    private let first: Int
    private var shapeNow: Shape
    private var heightNow: Int
    private var dustOldestNow: Int
    private var changes: [UInt8] = []
    private var outputs: [Int: Output] = [:]
    private var snapshots: [Int: Snapshot] = [:]
    private var queriesNow: [Query] = []
    private var failingNow: ((String, String) -> Bool)?
    private var busyNow: ((String, String, Int) -> RouteRefusalCode?)?
    private var wrongNow: ((String, String) -> Bool)?
    private var dustGoneNow = false
    private var moveOnNow: (prefix: String, height: Int)?
    /// The wallet's coins, as an earlier sync settled them, with no path read yet.
    let coins: [WalletCoin]

    /// A world of `shape` for the wallet of `followPhrase` (BIP-39's test phrase), frozen at its height.
    init(_ shape: Shape) throws {
        let keys = try keysFromSecret(followPhrase)
        self.keys = keys
        owner = [UInt8](try XCTUnwrap(keys.dustPublicKey()))
        first = shape.height
        shapeNow = shape
        heightNow = shape.height
        dustOldestNow = shape.height
        let type = try Bytes.fromHex(Self.token, length: 32)
        coins = try shape.coins.map { c in
            let nonce = drawnBytes(500 + c.position, 32)
            return WalletCoin(
                position: c.position,
                commitment: Bytes.hex(try RustLibrary.coinCommitment(nonce: nonce, type: type, value: String(c.value), coinPublicKey: keys.coinPublicKey())),
                nonce: Bytes.hex(nonce), type: Self.token, value: String(c.value),
                nullifier: Bytes.hex(try RustLibrary.coinNullifier(nonce: nonce, type: type, value: String(c.value), keys: keys)),
                foundAt: shape.height, spentEntries: [], spend: nil, cleanReads: [], pathHeight: nil, sentIn: nil)
        }
        try freeze()
    }

    // MARK: - What a test sets and reads

    /// The served height: the latest routes' and `X-Umbra-Height`'s.
    var height: Int {
        get { lock.withLock { heightNow } }
        set { lock.withLock { heightNow = newValue } }
    }

    /// The parameters route's answer: the transfer fixture's sync's, until a test serves another network's prices.
    var parametersText: String {
        get { lock.withLock { parametersNow } }
        set { lock.withLock { parametersNow = newValue } }
    }

    /// Calls answered `500` while this says so for the area and the name.
    var failing: ((String, String) -> Bool)? {
        get { lock.withLock { failingNow } }
        set { lock.withLock { failingNow = newValue } }
    }

    /// Calls refused `503` with the code this gives for the area, the name and the height, `server-busy` or `height-busy`,
    /// and a `Retry-After` of 10 ms.
    var busy: ((String, String, Int) -> RouteRefusalCode?)? {
        get { lock.withLock { busyNow } }
        set { lock.withLock { busyNow = newValue } }
    }

    /// Calls answered with cells of zeros (records that fail their check) while this says so.
    var wrong: ((String, String) -> Bool)? {
        get { lock.withLock { wrongNow } }
        set { lock.withLock { wrongNow = newValue } }
    }

    /// Every route of `mod-dust` answered `404` while set: the server no longer serves it.
    var dustGone: Bool {
        get { lock.withLock { dustGoneNow } }
        set { lock.withLock { dustGoneNow = newValue } }
    }

    /// At the first request whose path starts with `prefix`, the served height becomes `height` and Dust's window starts
    /// there: a Dust read of an older height is refused `410 height-gone`.
    var moveOn: (prefix: String, height: Int)? {
        get { lock.withLock { moveOnNow } }
        set { lock.withLock { moveOnNow = newValue } }
    }

    var queries: [Query] { lock.withLock { queriesNow } }

    /// The calls to `name` of `area` answered so far, from the `from`-th query on.
    func calls(_ area: String, _ name: String, from: Int = 0) -> [Query] {
        Array(queries[from...]).filter { $0.area == area && $0.name == name }
    }

    /// The first-coin record of a chain as it is now.
    func record(_ chain: Chain) throws -> [UInt8] {
        try firstCoinRecord(FirstCoinValues(initialNonce: drawnBytes(900 + chain.index, 32), initialValue: Unsigned128(0), creationTime: time - 7 * Self.day,
                                            position: UInt64(chain.position), nightValue: chain.nightValue, spentTime: chain.spentTime))
    }

    /// The next height: the Night of chain `index` spent at `spentTime`, its record changed in place and logged. Returns
    /// the log's entry.
    func spendNight(_ index: Int, at spentTime: UInt64) throws -> [UInt8] {
        try lock.withLock {
            let i = try XCTUnwrap(shapeNow.chains.firstIndex { $0.index == index })
            shapeNow.chains[i].spentTime = spentTime
            let change = try firstCoinChange(index: index, spentTime: spentTime)
            changes += change
            heightNow += 1
            try freeze()
            return change
        }
    }

    /// The next height: an output to the wallet of `value` appended to the shielded tree, found by the wallet's scan (its
    /// entry's first pad is the wallet's) and settled by its record. Returns its position.
    func receive(_ value: UInt64) throws -> Int {
        try lock.withLock {
            let position = shapeNow.shieldedSize
            outputs[position] = try output(value: value, seed: 700 + position)
            shapeNow.shieldedSize += 1
            heightNow += 1
            try freeze()
            return position
        }
    }

    /// The wallet of `followPhrase` against this world, holding the world's shielded coins as settled by an earlier sync
    /// with no path read yet, and no Dust yet; of the synthetic chain's network, its PIR client the plain one.
    func wallet() throws -> Wallet {
        var options = WalletOptions()
        options.network = Self.network
        options.dust = true
        options.sync.expectedGenesis = Self.genesis
        options.sync.heightAheadSeconds = 0.02
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: keys, options: options, storage: MemoryStorage(), transport: self,
                                         scanner: CoreScanner(threads: 2))
        wallet.pirTables = plainPirTables
        wallet.shielded.state.coins = coins
        return wallet
    }

    /// A transfer of `amount` of the world's token to the synthetic chain's recipient.
    func request(_ amount: String) throws -> TransferRequest {
        TransferRequest(tokenType: Data(try Bytes.fromHex(Self.token, length: 32)), amount: amount, to: Self.recipient)
    }

    // MARK: - The chain at a height

    /// An output to the wallet: a ciphertext whose point is a real one (the fixture's first entry's), whose element 0 is
    /// the wallet's first pad of it and whose elements 1 to 5 are the coin's fields plus the other pads, in the field.
    private func output(value: UInt64, seed: Int) throws -> Output {
        let point = Array(Self.fixtureEntries[0..<commitmentPointBytes])
        let pads = try XCTUnwrap(try RustLibrary.pads(point, keys))
        func pad(_ i: Int) -> [UInt8] { Array(pads[(32 * i)..<(32 * i + 32)]) }
        let nonce = drawnBytes(seed, 32)
        let type = try Bytes.fromHex(Self.token, length: 32)
        func low(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: 32 - bytes.count) }
        var amount = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { amount[i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
        let messages = [low([nonce[31]]), low(Array(nonce[0..<31])), low([type[31]]), low(Array(type[0..<31])), low(amount)]
        let ciphertext = point + pad(0) + messages.enumerated().flatMap { i, m in Self.addModPrime(pad(i + 1), m) }
        let commitment = try RustLibrary.coinCommitment(nonce: nonce, type: type, value: String(value), coinPublicKey: keys.coinPublicKey())
        return Output(entry: Array(ciphertext[0..<commitmentEntryBytes]), record: try readRecord(commitment: commitment, ciphertext: ciphertext),
                      commitment: commitment)
    }

    /// (a + b) mod p for a below p and b below 2^248, 32 bytes little-endian.
    private static func addModPrime(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var sum = [UInt8](repeating: 0, count: 33)
        var carry = 0
        for i in 0..<32 {
            let s = Int(a[i]) + Int(b[i]) + carry
            sum[i] = UInt8(s & 0xff)
            carry = s >> 8
        }
        sum[32] = UInt8(carry)
        let prime = scalarFieldPrime + [0]
        let below = (0..<33).reversed().first { sum[$0] != prime[$0] }.map { sum[$0] < prime[$0] } ?? false
        if !below {
            var borrow = 0
            for i in 0..<33 {
                let d = Int(sum[i]) - Int(prime[i]) - borrow
                sum[i] = UInt8((d + 256) & 0xff)
                borrow = d < 0 ? 1 : 0
            }
        }
        return Array(sum[0..<32])
    }

    /// A tree of `size` positions, `value(i)` stored at position i: its group records, its full groups' roots, its open
    /// group's root and its root.
    private func tree(_ size: Int, _ value: (Int) throws -> [UInt8]) throws -> Tree {
        let hash = RustTreeHash()
        var records: [Int: [UInt8]] = [:]
        var closed: [UInt8] = []
        var open = zeroNode()
        for g in 0..<((size + groupSize - 1) / groupSize) {
            let filled = Swift.min(groupSize, size - g * groupSize)
            var record = [UInt8](repeating: 0, count: merkleGroupRecordBytes)
            for s in 0..<filled { record.replaceSubrange((s * nodeBytes)..<((s + 1) * nodeBytes), with: try value(g * groupSize + s)) }
            records[g] = record
            let root = try groupRootOf(hash, record: record, filled: filled)
            if filled == groupSize { closed += root } else { open = root }
        }
        let root = try rootFromGroups(hash, roots: GroupRoots(size: size, closedRoots: closed, openRoot: open))
        return Tree(records: records, closedRoots: closed, openRoot: open, root: root)
    }

    /// Where each record of each name lies: the keys of each `table/row`.
    private func rowsOf(_ records: [String: [Int: [UInt8]]], _ manifest: Manifest) throws -> [String: [String: [Int]]] {
        var out: [String: [String: [Int]]] = [:]
        for (name, list) in records {
            let entry = manifest.names[name]!
            var rows: [String: [Int]] = [:]
            for key in list.keys.sorted() {
                let place = try Profile.ipirSp1.placeRecord(recordBytes: entry.tableBytes!, layout: Layout(rows: entry.rows!, tables: entry.tables!), key: key)
                rows["\(place.table)/\(place.row)", default: []].append(key)
            }
            out[name] = rows
        }
        return out
    }

    private func freeze() throws {
        let h = heightNow
        let shape = shapeNow
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let blockTime = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(time)))
        let blockHash = Bytes.hex(drawnBytes(h + 7, 32))
        func etag(_ module: SyncModule, _ era: Int, _ name: String, _ bytes: [UInt8]) throws -> String {
            try fileEtag(genesis: Self.genesis, era: era, module: module.rawValue, name: name, bytes: bytes)
        }

        // The shielded half: the coins' commitments in the tree, the fixture's entries in the file but where an output
        // to the wallet lies.
        var coinAt: [Int: [UInt8]] = [:]
        for c in coins { coinAt[c.position] = try Bytes.fromHex(c.commitment, length: 32) }
        for (p, o) in outputs { coinAt[p] = o.commitment }
        let shieldedTree = try tree(shape.shieldedSize) { coinAt[$0] ?? drawnBytes(10_000 + $0, 32) }
        var commitments = [UInt8](repeating: 0, count: shape.shieldedSize * commitmentEntryBytes)
        for i in 0..<shape.shieldedSize {
            let entry = outputs[i]?.entry ?? Array(Self.fixtureEntries[((i % 15) * 36)..<((i % 15) * 36 + 36)])
            commitments.replaceSubrange((i * 36)..<((i + 1) * 36), with: entry)
        }
        let shieldedFiles = ["commitments": commitments, "nullifiers": drawnBytes(77, 7 * 4), "paths": shieldedTree.closedRoots]
        var se: [String: String] = [:]
        for (name, bytes) in shieldedFiles { se[name] = try etag(.shielded, 0, name, bytes) }
        let shieldedManifest = Manifest(
            module: .shielded, format: manifestFormat, genesis: Self.genesis, height: h, blockHash: blockHash, blockTime: blockTime, oldestHeight: h,
            globalTtl: 1_209_600, eraFirstHeight: nil, parameters: nil, profile: .ipirSp1,
            names: ["commitments": NameEntry(fileBytes: 36, tableBytes: 98, entries: shape.shieldedSize, tables: 1, rows: 2048, cols: 2048, etag: se["commitments"]!),
                    "nullifiers": NameEntry(fileBytes: 7, tableBytes: 33, entries: 4, tables: 1, rows: 2048, cols: 2048, etag: se["nullifiers"]!),
                    "paths": NameEntry(fileBytes: 32, tableBytes: 8192, tables: 1, rows: 2048, cols: 4096, root: Bytes.hex(shieldedTree.root),
                                       openRoot: Bytes.hex(shieldedTree.openRoot), etag: se["paths"]!)])
        let shieldedRecords = ["paths": shieldedTree.records, "commitments": outputs.mapValues(\.record)]

        // The Dust half: each chain's first coin in the commitment tree, its Night record in the generation tree and the
        // first-coins table, its owner's 4 bytes in the map.
        let ownerEntry = try firstCoinMapEntry(owner: owner)
        var map = [UInt8](repeating: 0, count: shape.firstCoins * firstCoinMapEntryBytes)
        for i in 0..<shape.firstCoins {
            var other = drawnBytes(20_000 + i, 4)
            if other == ownerEntry { other[0] ^= 1 }
            map.replaceSubrange((i * 4)..<((i + 1) * 4), with: other)
        }
        var firstCoins: [Int: [UInt8]] = [:]
        var commitmentAt: [Int: [UInt8]] = [:]
        var generationAt: [Int: [UInt8]] = [:]
        for chain in shape.chains {
            let record = try record(chain)
            firstCoins[chain.index] = record
            map.replaceSubrange((chain.index * 4)..<((chain.index + 1) * 4), with: ownerEntry)
            commitmentAt[chain.position] = try RustDust.commitment(try qualified(try firstCoinOf(owner: owner, record: record), owner: owner))
            generationAt[chain.index] = try RustDust.generationValue(try generationInfo(owner: owner, record: record))
        }
        let dustTree = try tree(shape.dustSize) { commitmentAt[$0] ?? drawnBytes(30_000 + $0, 32) }
        let generationTree = try tree(shape.firstCoins) { generationAt[$0] ?? drawnBytes(40_000 + $0, 32) }
        let dustFiles: [String: [UInt8]] = ["first-coins": map, "first-coins-changes": changes, "paths": dustTree.closedRoots,
                                            "generation-paths": generationTree.closedRoots, "spends": [], "spends-chunks": []]
        var de: [String: String] = [:]
        for (name, bytes) in dustFiles { de[name] = try etag(.dust, Self.era, name, bytes) }
        let g = shape.generationTables
        let dustManifest = Manifest(
            module: .dust, format: manifestFormat, genesis: Self.genesis, height: h, blockHash: blockHash, blockTime: blockTime, oldestHeight: h, globalTtl: 3600,
            eraFirstHeight: Self.era, parameters: Self.dustParameters, profile: .ipirSp1,
            names: ["spends": NameEntry(chunkEntries: 4096, entries: 0, etag: de["spends"]!),
                    "paths": NameEntry(fileBytes: 32, tableBytes: 8192, leaves: shape.dustSize, tables: shape.dustTables, rows: 2048, cols: 4096,
                                       root: Bytes.hex(dustTree.root), openRoot: Bytes.hex(dustTree.openRoot), etag: de["paths"]!),
                    "first-coins": NameEntry(fileBytes: 4, tableBytes: 64, entries: shape.firstCoins, tables: 1, rows: 2048, cols: 2048, changed: [[h]],
                                             etag: de["first-coins"]!),
                    "first-coins-changes": NameEntry(fileBytes: 8, entries: changes.count / firstCoinChangeBytes, etag: de["first-coins-changes"]!),
                    "generation-paths": NameEntry(fileBytes: 32, tableBytes: 8192, tables: g, rows: 2048, cols: 4096, root: Bytes.hex(generationTree.root),
                                                  openRoot: Bytes.hex(generationTree.openRoot), changed: Array(repeating: [h, h], count: g),
                                                  etag: de["generation-paths"]!)])
        let dustRecords = ["paths": dustTree.records, "generation-paths": generationTree.records, "first-coins": firstCoins]
        snapshots[h] = Snapshot(
            shielded: ModuleAt(files: shieldedFiles, etags: se, manifest: shieldedManifest, records: shieldedRecords, rows: try rowsOf(shieldedRecords, shieldedManifest)),
            dust: ModuleAt(files: dustFiles, etags: de, manifest: dustManifest, records: dustRecords, rows: try rowsOf(dustRecords, dustManifest)))
    }

    /// What a module serves as of height `h`: the last height frozen at or below it.
    private func at(_ h: Int, _ area: String) -> ModuleAt {
        let s = stride(from: h, through: first, by: -1).lazy.compactMap { self.snapshots[$0] }.first!
        return area == "shielded" ? s.shielded : s.dust
    }

    // MARK: - The routes

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try lock.withLock { try answer(request) }
    }

    private func json(_ status: Int, _ body: String, _ named: [String: String]) -> HTTPResponse {
        HTTPResponse(status: status, headers: named.merging(["content-type": "application/json"]) { a, _ in a }, body: Data(body.utf8))
    }

    private func answer(_ request: HTTPRequest) throws -> HTTPResponse {
        let path = request.url.path
        if let move = moveOnNow, path.hasPrefix(move.prefix) {
            moveOnNow = nil
            heightNow = move.height
            dustOldestNow = move.height
        }
        let named = ["x-umbra-height": String(heightNow)]
        if path == "/chain/parameters" { return json(200, parametersNow, named) }
        // A route of no module served: the server's own `404`, not a module's refusal.
        if dustGoneNow && path.hasPrefix("/dust/") { return StandInUnshielded.notFound(path) }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == "shielded" || parts[0] == "dust" else { return StandInUnshielded.notFound(path) }
        let area = parts[0]
        if parts.count == 2 && parts[1] == "manifest" { return json(200, try writeManifest(at(heightNow, area).manifest), named) }
        if parts.count == 3 && parts[1] == "file" { return file(at(heightNow, area), parts[2], request, named) }
        guard parts.count >= 3, let h = Int(parts[1]) else { return StandInUnshielded.notFound(path) }
        func refusal(_ status: Int, _ code: String) -> HTTPResponse {
            json(status, #"{"code":"\#(code)","message":"height \#(h): refused by the stand-in","latest":\#(heightNow),"manifest":"/\#(area)/manifest"}"#,
                 named.merging(["retry-after": "1"]) { a, _ in a })
        }
        if h > heightNow { return refusal(409, "height-ahead") }
        if h < (area == "dust" ? dustOldestNow : first) { return refusal(410, "height-gone") }
        let module = at(h, area)
        switch (parts[2], parts.count) {
        case ("manifest", 3): return json(200, try writeManifest(module.manifest), named)
        case ("file", 4): return file(module, parts[3], request, named)
        case ("masks", _): return HTTPResponse(status: 200, headers: named, body: Data(count: MasksFile.blockMasksBytes))
        case ("query", 4):
            let name = parts[3]
            guard let entry = module.manifest.names[name], let rows = entry.rows, let cols = entry.cols, let tables = entry.tables else {
                return StandInUnshielded.notFound(path)
            }
            let body = [UInt8](request.body ?? Data())
            let per = try Profile.ipirSp1.requestBytes(rows: rows)
            let requests = body.count / per
            if let code = busyNow?(area, name, h) {
                queriesNow.append(Query(area: area, height: h, name: name, requests: requests, status: 503))
                return json(503, #"{"code":"\#(code.rawValue)","message":"the stand-in is busy","latest":\#(heightNow),"manifest":"/\#(area)/\#(heightNow)/manifest"}"#,
                            ["x-umbra-height": String(heightNow), "retry-after": "0.01"])
            }
            if failingNow?(area, name) == true {
                queriesNow.append(Query(area: area, height: h, name: name, requests: requests, status: 500))
                return json(500, #"{"code":"internal","message":"the stand-in fails this call"}"#, named)
            }
            queriesNow.append(Query(area: area, height: h, name: name, requests: requests, status: 200))
            let size = try Profile.ipirSp1.answerBytes(cols: cols)
            // A wrong answer: the right cells, but the first cell of each record changed (in a group record, leaf 0's), so
            // that what fails is the record's own check (a group's root), not the place of a coin of the wallet's.
            let wrong = wrongNow?(area, name) == true
            let header = Profile.ipirSp1.headerBytes + Profile.ipirSp1.answerDigestBytes
            let counts = request.url.query?.split(separator: "&").first { $0.hasPrefix("counts=") }.map { $0.dropFirst("counts=".count).split(separator: ",").map { Int($0)! } }
            let each = try counts ?? Array(repeating: Profile.ipirSp1.requestsPerTable(tables: tables), count: tables)
            let tableOf = each.enumerated().flatMap { t, count in Array(repeating: t, count: count) }
            var out = [UInt8](repeating: 0, count: requests * size)
            for i in 0..<requests {
                let row = (0..<4).reduce(0) { $0 | Int(body[i * per + $1]) << (8 * $1) }
                for b in 0..<4 { out[i * size + b] = UInt8(truncatingIfNeeded: row >> (8 * b)) }
                for key in module.rows[name]?["\(tableOf[i])/\(row)"] ?? [] {
                    let place = try Profile.ipirSp1.placeRecord(recordBytes: entry.tableBytes!, layout: Layout(rows: rows, tables: tables), key: key)
                    for (c, right) in try recordCells(module.records[name]![key]!).enumerated() {
                        let cell = wrong && c == 0 ? right ^ 1 : right
                        let o = i * size + header + 2 * (place.firstColumn + c)
                        out[o] = UInt8(cell & 0xff)
                        out[o + 1] = UInt8(cell >> 8)
                    }
                }
            }
            return HTTPResponse(status: 200, headers: named, body: Data(out))
        default:
            return StandInUnshielded.notFound(path)
        }
    }

    /// A file route's answer, as the core's binary routes give it: a range from its first byte on with the
    /// `Content-Range` of what is sent, `416` with the file's size for a range past its end, `412` for an `If-Match`
    /// that is not the file's `ETag`.
    private func file(_ module: ModuleAt, _ name: String, _ request: HTTPRequest, _ named: [String: String]) -> HTTPResponse {
        guard let bytes = module.files[name], let etag = module.etags[name] else { return StandInUnshielded.notFound(request.url.path) }
        var headers = named
        headers["etag"] = "\"\(etag)\""
        let ifMatch = request.headers["If-Match"]
        guard let range = request.headers["Range"], range.hasPrefix("bytes=") else {
            if let ifMatch, ifMatch != headers["etag"] { return HTTPResponse(status: 412, headers: headers, body: Data()) }
            return HTTPResponse(status: 200, headers: headers, body: Data(bytes))
        }
        let ends = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        let start = Int(ends[0])!
        if start >= bytes.count {
            headers["content-range"] = "bytes */\(bytes.count)"
            return HTTPResponse(status: 416, headers: headers, body: Data())
        }
        if let ifMatch, ifMatch != headers["etag"] { return HTTPResponse(status: 412, headers: headers, body: Data()) }
        let last = ends[1].isEmpty ? bytes.count - 1 : Swift.min(Int(ends[1])!, bytes.count - 1)
        headers["content-range"] = "bytes \(start)-\(last)/\(bytes.count)"
        return HTTPResponse(status: 206, headers: headers, body: Data(bytes[start...last]))
    }
}
