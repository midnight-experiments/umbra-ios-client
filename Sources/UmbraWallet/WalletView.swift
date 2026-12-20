// The wallet as the screens draw it (`WalletView` of the web wallet's `src/wallet.ts`), and a sync's report, as JSON in
// the web wallet's shape: the keys in the order its objects are built, absent fields left out, values above 2^53 as
// decimal strings. `umbra-sync --out` writes `{ view, reports }` with these, as `scripts/headless-sync.ts --out` does.
// The Dust part is null for a wallet with no Dust half; `following` is null while the wallet does not follow new heights,
// and `socket` until a socket was opened (kept, as stopped, after a stop); `send.prepared` is null (a transfer under way
// is the app's, not the view's) and `send.sent` holds the transfers sent (`SentTransfer`). Each type has a public initializer, so the app's fixture wallet (its UI tests) can make a
// view without a sync. `served` says which of the two sync modules the server serves; `unshielded` is null for a wallet
// that does not read unshielded tokens (no unshielded key, or `WalletOptions.unshielded` off).

import Foundation
import UmbraClient

/// One coin as the screens show it.
public struct CoinView: Sendable {
    public let position: Int
    public let commitment: String
    public let nullifier: String
    public let type: String
    public let nonce: String
    public let value: String
    public let spent: Bool
    public let spentHeight: Int?
    public let spentTransaction: Int?
    public let foundAt: Int
    /// The height of the root its path was last assembled against; nil while its group is unread.
    public let pathHeight: Int?
    public let sentIn: String?
    public let groupReadFull: Bool

    public init(position: Int, commitment: String, nullifier: String, type: String, nonce: String, value: String, spent: Bool,
                spentHeight: Int?, spentTransaction: Int?, foundAt: Int, pathHeight: Int?, sentIn: String?, groupReadFull: Bool) {
        self.position = position
        self.commitment = commitment
        self.nullifier = nullifier
        self.type = type
        self.nonce = nonce
        self.value = value
        self.spent = spent
        self.spentHeight = spentHeight
        self.spentTransaction = spentTransaction
        self.foundAt = foundAt
        self.pathHeight = pathHeight
        self.sentIn = sentIn
        self.groupReadFull = groupReadFull
    }
}

/// A table the wallet calls, as the last manifest gives it, with the sizes of a request and an answer.
public struct TableView: Sendable {
    public let module: String
    public let name: String
    /// Its records: the entries, or the tree's leaves for a group table.
    public let records: Int?
    public let tables: Int
    public let rows: Int
    public let cols: Int
    public let requestBytes: Int
    public let answerBytes: Int

    public init(module: String, name: String, records: Int?, tables: Int, rows: Int, cols: Int, requestBytes: Int, answerBytes: Int) {
        self.module = module
        self.name = name
        self.records = records
        self.tables = tables
        self.rows = rows
        self.cols = cols
        self.requestBytes = requestBytes
        self.answerBytes = answerBytes
    }
}

/// One Dust chain as the screens show it: where it stands, its Night, its last coin (the ledger's `QualifiedDustOutput`
/// fields and its commitment), and what it is worth at the view's time.
public struct ChainView: Sendable {
    public let index: Int
    public let firstPosition: Int
    public let position: Int
    public let steps: Int
    public let status: String
    /// Stars, decimal.
    public let nightValue: String
    /// Seconds since 1970, decimal; nil while the Night is unspent.
    public let nightSpentTime: String?
    /// Specks, decimal.
    public let initialValue: String
    /// As `toISOString` writes it.
    public let ctime: String
    public let seq: Int
    /// A field element in decimal, as the web wallet writes a `bigint`.
    public let nonce: String
    /// A field element in decimal.
    public let commitment: String
    /// The Night output's initial nonce, hex.
    public let backingNight: String
    /// What the chain's last coin is worth at the view's time, in specks.
    public let value: String
    /// What a coin of this chain below its cap gains in a second, in specks: the ledger's own figure; 0 once its Night is
    /// spent.
    public let perSecond: String
    public let commitmentPathHeight: Int?
    public let generationPathHeight: Int?
    public let sentIn: String?

    public init(index: Int, firstPosition: Int, position: Int, steps: Int, status: String, nightValue: String, nightSpentTime: String?,
                initialValue: String, ctime: String, seq: Int, nonce: String, commitment: String, backingNight: String, value: String,
                perSecond: String, commitmentPathHeight: Int?, generationPathHeight: Int?, sentIn: String?) {
        self.index = index
        self.firstPosition = firstPosition
        self.position = position
        self.steps = steps
        self.status = status
        self.nightValue = nightValue
        self.nightSpentTime = nightSpentTime
        self.initialValue = initialValue
        self.ctime = ctime
        self.seq = seq
        self.nonce = nonce
        self.commitment = commitment
        self.backingNight = backingNight
        self.value = value
        self.perSecond = perSecond
        self.commitmentPathHeight = commitmentPathHeight
        self.generationPathHeight = generationPathHeight
        self.sentIn = sentIn
    }
}

/// The Dust half as the screens show it.
public struct DustView: Sendable {
    public let height: Int?
    public let blockTime: String?
    public let eraFirstHeight: Int?
    public let chains: [ChainView]
    /// Specks, decimal: the chains' values at `at`.
    public let balance: String
    /// Specks, decimal: what the chains whose NIGHT is unspent can hold at most (NIGHT × the Dust ratio), as the web
    /// wallet's view gives it to a dApp's `getDustBalance`.
    public let cap: String
    /// The time the chains are valued at, as `toISOString` writes it.
    public let at: String
    public let pending: Int

    public init(height: Int?, blockTime: String?, eraFirstHeight: Int?, chains: [ChainView], balance: String, cap: String = "0", at: String,
                pending: Int) {
        self.height = height
        self.blockTime = blockTime
        self.eraFirstHeight = eraFirstHeight
        self.chains = chains
        self.balance = balance
        self.cap = cap
        self.at = at
        self.pending = pending
    }
}

/// One unshielded output as the screens show it.
public struct UnshieldedOutputView: Sendable {
    public let intentHash: String
    public let outputNo: Int
    public let type: String
    /// In the token's smallest unit, decimal.
    public let value: String
    /// The block that created it and the transaction's index in it.
    public let height: Int
    public let txIndex: Int
    /// The creating block's time; nil for a row a topic's frame brought and no route's answer has given yet.
    public let blockTime: String?
    public let spent: Bool
    public let spentHeight: Int?
    public let spentTransaction: Int?
    /// The hash of a transfer this wallet sent that spends it, until a row shows it spent.
    public let sentIn: String?

    public init(intentHash: String, outputNo: Int, type: String, value: String, height: Int, txIndex: Int, blockTime: String?, spent: Bool,
                spentHeight: Int?, spentTransaction: Int?, sentIn: String?) {
        self.intentHash = intentHash
        self.outputNo = outputNo
        self.type = type
        self.value = value
        self.height = height
        self.txIndex = txIndex
        self.blockTime = blockTime
        self.spent = spent
        self.spentHeight = spentHeight
        self.spentTransaction = spentTransaction
        self.sentIn = sentIn
    }
}

/// The last read of the unshielded routes that passed, and when it ended.
public struct UnshieldedReadView: Sendable {
    public let read: UnshieldedRead
    public let at: String

    public init(read: UnshieldedRead, at: String) {
        self.read = read
        self.at = at
    }
}

/// The subscription to `unshielded.changes` on the socket: not taken, taken, or refused by the server.
public enum UnshieldedTopicState: String, Sendable {
    case none, subscribed, refused
}

/// The unshielded outputs as the screens show them.
public struct UnshieldedView: Sendable {
    /// The wallet's unshielded address, Bech32m text of its network: what the reads name.
    public let address: String
    /// Whether the server serves `mod-unshielded`: nil until a read was answered or refused.
    public let served: Bool?
    /// Why the last read failed; nil when it passed.
    public let problem: String?
    /// The height the rows are synced to; nil before the first read.
    public let height: Int?
    public let outputs: [UnshieldedOutputView]
    /// Per token type: the sum of the unspent rows, and of those no transfer sent by this wallet spends.
    public let balances: [(type: String, value: String, spendable: String)]
    public let topic: UnshieldedTopicState
    /// Whether the rows are at a height the topic's next frame follows: then nothing is read.
    public let inStep: Bool
    public let lastRead: UnshieldedReadView?

    public init(address: String, served: Bool?, problem: String?, height: Int?, outputs: [UnshieldedOutputView],
                balances: [(type: String, value: String, spendable: String)], topic: UnshieldedTopicState = .none, inStep: Bool = false,
                lastRead: UnshieldedReadView? = nil) {
        self.address = address
        self.served = served
        self.problem = problem
        self.height = height
        self.outputs = outputs
        self.balances = balances
        self.topic = topic
        self.inStep = inStep
        self.lastRead = lastRead
    }
}

/// The wallet as the screens show it.
public struct WalletView: Sendable {
    public let walletId: String
    public let server: String
    public let network: String
    public let addresses: WalletAddressesView
    public let genesis: String?
    public let shieldedHeight: Int?
    public let shieldedBlockTime: String?
    public let entries: Int
    public let coins: [CoinView]
    public let balances: [(type: String, value: String)]
    public let pending: Int
    public let dust: DustView?
    public let parameters: JSONValue?
    public let prover: String?
    public let node: String?
    /// Whether a Dust coin can pay a fee now, from the last sync's paths.
    public let feeReady: Bool
    public let tables: [TableView]
    public let held: [(what: String, bytes: Int)]
    public let padding: String
    /// The following of new heights; nil while the wallet does not follow.
    public let following: FollowingStatus?
    /// The WebSocket to the topics and what it brought: nil until one is opened; kept, as stopped, after a stop.
    public let socket: SocketView?
    /// The delay, in blocks, before an update reads privately what was found; and the blocks left before that read
    /// (0: due), nil when nothing waits.
    public let readDelay: Int
    public let readIn: Int?
    /// The transfers sent, oldest first.
    public let sent: [SentTransfer]
    /// Whether the server serves `mod-shielded` and `mod-dust`: nil until asked, false when it answered `404`.
    public let served: (shielded: Bool?, dust: Bool?)
    /// The unshielded outputs; nil for a wallet that does not read them.
    public let unshielded: UnshieldedView?

    public init(walletId: String, server: String, network: String, addresses: WalletAddressesView, genesis: String?, shieldedHeight: Int?,
                shieldedBlockTime: String?, entries: Int, coins: [CoinView], balances: [(type: String, value: String)], pending: Int,
                dust: DustView?, parameters: JSONValue?, prover: String?, node: String?, feeReady: Bool, tables: [TableView],
                held: [(what: String, bytes: Int)], padding: String, following: FollowingStatus? = nil, socket: SocketView? = nil,
                readDelay: Int = 0, readIn: Int? = nil, sent: [SentTransfer] = [], served: (shielded: Bool?, dust: Bool?) = (nil, nil),
                unshielded: UnshieldedView? = nil) {
        self.walletId = walletId
        self.server = server
        self.network = network
        self.addresses = addresses
        self.genesis = genesis
        self.shieldedHeight = shieldedHeight
        self.shieldedBlockTime = shieldedBlockTime
        self.entries = entries
        self.coins = coins
        self.balances = balances
        self.pending = pending
        self.dust = dust
        self.parameters = parameters
        self.prover = prover
        self.node = node
        self.feeReady = feeReady
        self.tables = tables
        self.held = held
        self.padding = padding
        self.following = following
        self.socket = socket
        self.readDelay = readDelay
        self.readIn = readIn
        self.sent = sent
        self.served = served
        self.unshielded = unshielded
    }
}

private func n(_ value: Int) -> JSONValue { .number(JSONNumber(value)) }
private func n(_ value: Double) -> JSONValue { .number(JSONNumber(value)) }
private func s(_ value: String) -> JSONValue { .string(value) }
private func orNull(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }
private func orNull(_ value: Int?) -> JSONValue { value.map(n) ?? .null }
private func boolOrNull(_ value: Bool?) -> JSONValue { value.map(JSONValue.bool) ?? .null }

extension UnshieldedRead {
    public var json: JSONValue {
        .object([("kind", s(kind)), ("pages", n(pages)), ("rows", n(rows)), ("changed", n(changed)), ("height", n(height))])
    }
}

extension UnshieldedSummary {
    public var json: JSONValue {
        var m: [(String, JSONValue)] = [("served", boolOrNull(served))]
        if let read { m.append(("read", read.json)) }
        if let error { m.append(("error", s(error))) }
        return .object(m)
    }
}

extension UnshieldedOutputView {
    public var json: JSONValue {
        var m: [(String, JSONValue)] = [("intentHash", s(intentHash)), ("outputNo", n(outputNo)), ("type", s(type)), ("value", s(value)),
                                        ("height", n(height)), ("txIndex", n(txIndex)), ("blockTime", orNull(blockTime)), ("spent", .bool(spent))]
        if let spentHeight, let spentTransaction { m += [("spentHeight", n(spentHeight)), ("spentTransaction", n(spentTransaction))] }
        if let sentIn { m.append(("sentIn", s(sentIn))) }
        return .object(m)
    }
}

extension UnshieldedView {
    /// As the web wallet's `WalletView.unshielded`, but for `address`: the web wallet writes the owner's 32 bytes in
    /// hex, this the Bech32m text the server takes.
    public var json: JSONValue {
        var last: JSONValue = .null
        if let lastRead, let members = lastRead.read.json.members { last = .object(members + [("at", s(lastRead.at))]) }
        let sums: [JSONValue] = balances.map { .object([("type", s($0.type)), ("value", s($0.value)), ("spendable", s($0.spendable))]) }
        var m: [(String, JSONValue)] = [("address", s(address)), ("served", boolOrNull(served)), ("problem", orNull(problem)), ("height", orNull(height))]
        m.append(("outputs", .array(outputs.map(\.json))))
        m.append(("balances", .array(sums)))
        m += [("topic", s(topic.rawValue)), ("inStep", .bool(inStep)), ("lastRead", last)]
        return .object(m)
    }
}

extension CoinView {
    public var json: JSONValue {
        var m: [(String, JSONValue)] = [("position", n(position)), ("commitment", s(commitment)), ("nullifier", s(nullifier)), ("type", s(type)),
                                        ("nonce", s(nonce)), ("value", s(value)), ("spent", .bool(spent))]
        if let spentHeight, let spentTransaction { m += [("spentHeight", n(spentHeight)), ("spentTransaction", n(spentTransaction))] }
        m.append(("foundAt", n(foundAt)))
        if let pathHeight { m.append(("pathHeight", n(pathHeight))) }
        if let sentIn { m.append(("sentIn", s(sentIn))) }
        m.append(("groupReadFull", .bool(groupReadFull)))
        return .object(m)
    }
}

extension ChainView {
    public var json: JSONValue {
        var m: [(String, JSONValue)] = [
            ("index", n(index)), ("firstPosition", n(firstPosition)), ("position", n(position)), ("steps", n(steps)), ("status", s(status)),
            ("nightValue", s(nightValue)), ("nightSpentTime", orNull(nightSpentTime)), ("initialValue", s(initialValue)), ("ctime", s(ctime)),
            ("seq", n(seq)), ("nonce", s(nonce)), ("commitment", s(commitment)), ("backingNight", s(backingNight)), ("value", s(value)),
            ("perSecond", s(perSecond)),
        ]
        if let commitmentPathHeight { m.append(("commitmentPathHeight", n(commitmentPathHeight))) }
        if let generationPathHeight { m.append(("generationPathHeight", n(generationPathHeight))) }
        if let sentIn { m.append(("sentIn", s(sentIn))) }
        return .object(m)
    }
}

extension DustView {
    public var json: JSONValue {
        .object([("height", orNull(height)), ("blockTime", orNull(blockTime)), ("eraFirstHeight", orNull(eraFirstHeight)),
                 ("chains", .array(chains.map(\.json))), ("balance", s(balance)), ("at", s(at)), ("pending", n(pending))])
    }
}

extension TableView {
    public var json: JSONValue {
        .object([("module", s(module)), ("name", s(name)), ("records", orNull(records)), ("tables", n(tables)), ("rows", n(rows)), ("cols", n(cols)),
                 ("requestBytes", n(requestBytes)), ("answerBytes", n(answerBytes))])
    }
}

extension WalletView {
    public var json: JSONValue {
        let readInValue: JSONValue = readIn.map(n) ?? .null
        let servedValue: JSONValue = .object([("shielded", boolOrNull(served.shielded)), ("dust", boolOrNull(served.dust))])
        let unshieldedValue: JSONValue = unshielded?.json ?? .null
        return .object([
            ("walletId", s(walletId)), ("server", s(server)), ("network", s(network)),
            ("addresses", .object([("shielded", s(addresses.shielded)), ("unshielded", orNull(addresses.unshielded)), ("dust", orNull(addresses.dust))])),
            ("genesis", orNull(genesis)),
            ("served", servedValue),
            ("shielded", .object([
                ("height", orNull(shieldedHeight)), ("blockTime", orNull(shieldedBlockTime)), ("entries", n(entries)),
                ("coins", .array(coins.map(\.json))),
                ("balances", .array(balances.map { .object([("type", s($0.type)), ("value", s($0.value))]) })),
                ("pending", n(pending)),
            ])),
            ("dust", dust?.json ?? .null),
            ("unshielded", unshieldedValue),
            ("parameters", parameters ?? .null),
            ("send", .object([("prover", orNull(prover)), ("node", orNull(node)), ("prepared", .null), ("sent", .array(sent.map(\.json))), ("feeReady", .bool(feeReady))])),
            ("tables", .array(tables.map(\.json))),
            ("held", .array(held.map { .object([("what", s($0.what)), ("bytes", n($0.bytes))]) })),
            ("padding", s(padding)),
            ("following", following?.json ?? .null),
            ("socket", socket?.json ?? .null),
            ("readDelay", n(readDelay)),
            ("readIn", readInValue),
        ])
    }
}

extension FollowingStatus {
    public var json: JSONValue {
        .object([("connected", .bool(connected)), ("inStep", .bool(inStep)), ("shieldedHeight", orNull(shieldedHeight)), ("dustHeight", orNull(dustHeight)),
                 ("frames", n(frames)), ("gaps", n(gaps))])
    }
}

extension SocketMessageView {
    public var json: JSONValue {
        .object([("topic", s(topic)), ("height", n(height)), ("entries", .object(entries.map { ($0.name, n($0.bytes)) })),
                 ("outcome", s(outcome.rawValue))])
    }
}

extension SocketFrameView {
    public var json: JSONValue {
        .object([("at", s(at)), ("type", s(type)), ("bytes", n(bytes)), ("height", orNull(height)), ("messages", .array(messages.map(\.json)))])
    }
}

extension SocketView {
    public var json: JSONValue {
        .object([
            ("url", s(url)), ("state", s(state.rawValue)), ("since", s(since)), ("topics", .array(topics.map(s))), ("frames", n(frames)),
            ("bytes", n(bytes)), ("gaps", n(gaps)), ("shieldedHeight", orNull(shieldedHeight)), ("dustHeight", orNull(dustHeight)),
            ("inStep", .bool(inStep)), ("tailReads", n(tailReads)), ("steps", n(steps)),
            ("unshieldedTopic", s(unshieldedTopic.rawValue)), ("unshieldedHeight", orNull(unshieldedHeight)),
            ("log", .array(log.map(\.json))), ("lastFrame", s(lastFrame)),
        ])
    }
}

extension PhaseCost {
    public var json: JSONValue {
        var m: [(String, JSONValue)] = [("phase", s(phase)), ("requests", n(requests)), ("calls", n(calls)), ("bytesUp", n(bytesUp)),
                                        ("bytesDown", n(bytesDown)), ("ms", n(ms)), ("networkMs", n(networkMs))]
        if let note { m.append(("note", s(note))) }
        return .object(m)
    }
}

extension CostTotals {
    public var json: JSONValue {
        .object([("requests", n(requests)), ("calls", n(calls)), ("bytesUp", n(bytesUp)), ("bytesDown", n(bytesDown)), ("ms", n(ms)),
                 ("networkMs", n(networkMs))])
    }
}

extension RequestLog {
    public var json: JSONValue {
        .object([("phase", s(phase)), ("method", s(method)), ("path", s(path)), ("status", n(status)), ("bytesUp", n(bytesUp)),
                 ("bytesDown", n(bytesDown)), ("ms", n(ms))])
    }
}

extension ShieldedSummary {
    public var json: JSONValue {
        .object([("height", n(height)), ("blockTime", s(blockTime)), ("entries", n(entries)), ("nullifiers", n(nullifiers)),
                 ("newEntries", n(newEntries)), ("newCandidates", n(newCandidates)), ("settled", n(settled)), ("dropped", n(dropped)),
                 ("pending", n(pending)), ("first", .bool(first))])
    }
}

extension DustSummary {
    public var json: JSONValue {
        .object([("height", n(height)), ("blockTime", s(blockTime)), ("eraFirstHeight", n(eraFirstHeight)), ("firstCoins", n(firstCoins)),
                 ("spends", n(spends)), ("leaves", n(leaves)), ("newCandidates", n(newCandidates)), ("newChains", n(newChains)), ("moved", n(moved)),
                 ("pending", n(pending)), ("first", .bool(first))])
    }
}

extension SyncReport {
    public var json: JSONValue {
        var m: [(String, JSONValue)] = [("startedAt", s(startedAt)), ("kind", s(kind)), ("scanner", s(scanner)), ("phases", .array(phases.map(\.json))),
                                        ("totals", totals.json), ("requests", .array(requests.map(\.json)))]
        if let shielded { m.append(("shielded", shielded.json)) }
        if let dust { m.append(("dust", dust.json)) }
        if let unshielded { m.append(("unshielded", unshielded.json)) }
        m.append(("log", .array(log.map(s))))
        if let error { m.append(("error", s(error))) }
        return .object(m)
    }
}
