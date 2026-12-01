// The wallet as the screens draw it (`WalletView` of the web wallet's `src/wallet.ts`), and a sync's report, as JSON in
// the web wallet's shape: the keys in the order its objects are built, absent fields left out, values above 2^53 as
// decimal strings. `umbra-sync --out` writes `{ view, reports }` with these, as `scripts/headless-sync.ts --out` does.
// Until phase 4 of the plan the Dust part is null; until phase 6 `following` and `socket` are null.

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
    public let parameters: JSONValue?
    public let prover: String?
    public let node: String?
    public let tables: [TableView]
    public let held: [(what: String, bytes: Int)]
    public let padding: String
}

private func n(_ value: Int) -> JSONValue { .number(JSONNumber(value)) }
private func n(_ value: Double) -> JSONValue { .number(JSONNumber(value)) }
private func s(_ value: String) -> JSONValue { .string(value) }
private func orNull(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }
private func orNull(_ value: Int?) -> JSONValue { value.map(n) ?? .null }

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

extension TableView {
    public var json: JSONValue {
        .object([("module", s(module)), ("name", s(name)), ("records", orNull(records)), ("tables", n(tables)), ("rows", n(rows)), ("cols", n(cols)),
                 ("requestBytes", n(requestBytes)), ("answerBytes", n(answerBytes))])
    }
}

extension WalletView {
    public var json: JSONValue {
        .object([
            ("walletId", s(walletId)), ("server", s(server)), ("network", s(network)),
            ("addresses", .object([("shielded", s(addresses.shielded)), ("unshielded", orNull(addresses.unshielded)), ("dust", orNull(addresses.dust))])),
            ("genesis", orNull(genesis)),
            ("shielded", .object([
                ("height", orNull(shieldedHeight)), ("blockTime", orNull(shieldedBlockTime)), ("entries", n(entries)),
                ("coins", .array(coins.map(\.json))),
                ("balances", .array(balances.map { .object([("type", s($0.type)), ("value", s($0.value))]) })),
                ("pending", n(pending)),
            ])),
            ("dust", .null),
            ("parameters", parameters ?? .null),
            ("send", .object([("prover", orNull(prover)), ("node", orNull(node)), ("prepared", .null), ("sent", .array([])), ("feeReady", .bool(false))])),
            ("tables", .array(tables.map(\.json))),
            ("held", .array(held.map { .object([("what", s($0.what)), ("bytes", n($0.bytes))]) })),
            ("padding", s(padding)),
            ("following", .null),
            ("socket", .null),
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

extension SyncReport {
    public var json: JSONValue {
        var m: [(String, JSONValue)] = [("startedAt", s(startedAt)), ("kind", s(kind)), ("scanner", s(scanner)), ("phases", .array(phases.map(\.json))),
                                        ("totals", totals.json), ("requests", .array(requests.map(\.json)))]
        if let shielded { m.append(("shielded", shielded.json)) }
        m.append(("log", .array(log.map(s))))
        if let error { m.append(("error", s(error))) }
        return .object(m)
    }
}
