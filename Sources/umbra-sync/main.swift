// umbra-sync: one sync of a wallet on macOS, without the app, for tests and comparisons with the web wallet. Ported from
// the web wallet's `scripts/headless-sync.ts`, with the same options and the same `--out` JSON (`{ view, reports }`):
//
//   umbra-sync [--server URL] [--env NAME] [--syncs N] [--history] [--out FILE] [--genesis HEX|any]
//              [--start-date YYYY-MM-DD] [--calls N] [--padding full|pad8|pad4|pow2|none] [--short] [--no-dust]
//              [--storage DIR] [--scan metal|cpu] [--scan-threads N] [--at TIME]
//              [--network NAME] [--unshielded] [--follow SECONDS]
//              [--draft auto|TYPE:AMOUNT]… [--to ADDRESS] [--now SECONDS] [--draft-out FILE]
//
// The mnemonic is read from the environment variable `--env` names (PSS_MNEMONIC_A by default) and handed to the
// Rust library in memory: it is never printed or written. The wallet's storage is in memory, so each run starts from
// nothing, unless `--storage` names a folder (files and one property list, nothing secret), from which a second run
// syncs incrementally. A wallet opened from a mnemonic syncs Dust unless `--no-dust` is given.
//
// `--unshielded` reads the wallet's unshielded outputs too (`/unshielded/outputs`, `/unshielded/changes`): the requests
// name the wallet's unshielded address, so it is off unless asked for, as in the app. `--network` is the network of the
// wallet's addresses (`preprod` by default; `preview` against a Preview server, which refuses another network's
// address). `--follow SECONDS` then follows the topics for that long, as the app does, and prints what the socket saw.
//
// `--scan` (not in `headless-sync.ts`) is where the commitments file is scanned: `metal` (the default, as the app's) on
// the Mac's GPU after its known scan passed, with the CPU's threads when it cannot be used (the reason is printed and
// the report names the scan that ran); `cpu` on the CPU's threads only. `--scan-threads` sets those threads.
//
// `--at` (not in `headless-sync.ts`) is the time the view values the Dust at, as `2026-12-01T01:42:30.123Z` or
// milliseconds since 1970; by default the time the view is made, as there. Two readings given the same time compare
// their balances exactly.
//
// `--draft` (not in `headless-sync.ts`; repeated for several) drafts a shielded transfer after the syncs, up to the
// unproved transaction (`transferInputs`, then the Rust library's `draftTransfer`), and writes what it took and its
// review as JSON to `--draft-out`, for `scripts/compare-transfer.sh`. Its value is `TYPE:AMOUNT` (a token type in 64 hex
// digits, base units) or `auto`, which picks cases from the coins that can be spent now (`autoDrafts` below). `--to` is
// the recipient's shielded address, `--now` the time in seconds since 1970 (now by default). Nothing is proved or sent;
// of the unproved transaction, a secret, only its length is written, and its bytes are zeroed once measured.

import Foundation
import PsClient
import UmbraClient
import UmbraWallet

struct Options {
    var server = "http://127.0.0.1:10540"
    var env = "PSS_MNEMONIC_A"
    var syncs = 1
    var wait = 0
    var history = false
    var out: String?
    var genesis = preprodGenesis
    var startDate: String?
    var short = false
    var padding: String?
    var calls = 4
    var noDust = false
    var storage: String?
    var scan = "metal"
    var scanThreads: Int?
    var at: String?
    var drafts: [String] = []
    var to: String?
    var now: UInt64?
    var draftOut: String?
    var network = "preprod"
    var unshielded = false
    var follow = 0
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(2)
}

func parse(_ arguments: [String]) -> Options {
    var o = Options()
    var i = 0
    func value(_ name: String) -> String {
        i += 1
        guard i < arguments.count else { fail("\(name) takes a value") }
        return arguments[i]
    }
    func number(_ name: String) -> Int {
        guard let n = Int(value(name)), n >= 0 else { fail("\(name) takes a whole number") }
        return n
    }
    while i < arguments.count {
        let a = arguments[i]
        switch a {
        case "--server": o.server = value(a)
        case "--env": o.env = value(a)
        case "--syncs": o.syncs = number(a)
        case "--wait": o.wait = number(a)
        case "--history": o.history = true
        case "--out": o.out = value(a)
        case "--genesis": o.genesis = value(a)
        case "--start-date": o.startDate = value(a)
        case "--short": o.short = true
        case "--padding": o.padding = value(a)
        case "--calls": o.calls = number(a)
        case "--no-dust": o.noDust = true
        case "--storage": o.storage = value(a)
        case "--scan":
            o.scan = value(a)
            if o.scan != "metal" && o.scan != "cpu" { fail("--scan is metal or cpu") }
        case "--scan-threads": o.scanThreads = number(a)
        case "--at": o.at = value(a)
        case "--draft":
            let spec = value(a)
            let parts = spec.split(separator: ":", omittingEmptySubsequences: false)
            if spec != "auto" && !(parts.count == 2 && Bytes.isLowerHex(String(parts[0]), bytes: 32) && !parts[1].isEmpty && parts[1].allSatisfy(\.isNumber)) {
                fail("--draft is auto or TYPE:AMOUNT (64 lowercase hex digits, base units)")
            }
            o.drafts.append(spec)
        case "--to": o.to = value(a)
        case "--now":
            guard let seconds = UInt64(value(a)) else { fail("--now is seconds since 1970") }
            o.now = seconds
        case "--draft-out": o.draftOut = value(a)
        case "--network": o.network = value(a)
        case "--unshielded": o.unshielded = true
        case "--follow": o.follow = number(a)
        default: fail("unknown option \(a)")
        }
        i += 1
    }
    return o
}

let options = parse(Array(CommandLine.arguments.dropFirst()))
if let padding = options.padding, Padding(rawValue: padding) == nil {
    fail("--padding is one of \(Padding.allCases.map(\.rawValue).joined(separator: ", "))")
}
guard let secret = ProcessInfo.processInfo.environment[options.env], !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
    fail("the environment variable \(options.env) holds no mnemonic")
}

func kb(_ n: Int) -> String {
    n >= 1_000_000 ? String(format: "%.2f MB", Double(n) / 1e6) : String(format: "%.1f kB", Double(n) / 1e3)
}

func pad(_ text: String, _ width: Int, left: Bool = false) -> String {
    let count = text.count
    if count >= width { return text }
    let fill = String(repeating: " ", count: width - count)
    return left ? text + fill : fill + text
}

func printReport(_ report: SyncReport) {
    let wall = report.wallMs.map { String(format: " in %.0f ms", $0) } ?? ""
    var out = "\n\(report.kind) sync at \(report.startedAt)\(wall) (scan: \(report.scanner))\(report.error.map { "  FAILED: \($0)" } ?? "")\n"
    out += pad("phase", 28, left: true) + pad("requests", 9) + pad("calls", 6) + pad("up", 11) + pad("down", 11) + pad("time", 10) + pad("network", 10) + "  note\n"
    func row(_ name: String, requests: Int, calls: Int, up: Int, down: Int, ms: Double, network: Double, note: String) {
        out += pad(name, 28, left: true) + pad(String(requests), 9) + pad(String(calls), 6) + pad(kb(up), 11) + pad(kb(down), 11)
            + pad(String(format: "%.0f ms", ms), 10) + pad(String(format: "%.0f ms", network), 10) + "  \(note)\n"
    }
    for p in report.phases {
        row(p.phase, requests: p.requests, calls: p.calls, up: p.bytesUp, down: p.bytesDown, ms: p.ms, network: p.networkMs, note: p.note ?? "")
    }
    let t = report.totals
    row("total", requests: t.requests, calls: t.calls, up: t.bytesUp, down: t.bytesDown, ms: t.ms, network: t.networkMs,
        note: "the phases' times added up; the two halves run at the same time")
    for line in report.log { out += "  log: \(line)\n" }
    FileHandle.standardOutput.write(Data(out.utf8))
}

/// The owner of the follower for `--follow`: it runs the work the follower asks for, one piece at a time, on this actor
/// (the follower's events and its work alike), and at the end waits for the piece under way before the final view.
actor FollowOwner {
    let wallet: Wallet
    let follow: Follow
    var works = 0
    private var busy = false

    init(_ wallet: Wallet, _ follow: Follow) {
        self.wallet = wallet
        self.follow = follow
    }

    func run() async {
        await follow.run(due: { Task { await self.work() } }, changed: {})
    }

    func work() async {
        while busy { try? await Task.sleep(nanoseconds: 50_000_000) }
        busy = true
        works += 1
        await follow.work()
        busy = false
    }

    func view() -> SocketView { follow.socketView }

    /// Stops following, then waits for the work under way: a piece asked for after the stop does nothing.
    func stop() async {
        wallet.stopFollowing()
        while busy { try? await Task.sleep(nanoseconds: 50_000_000) }
    }
}

func run() async -> Int32 {
    var walletOptions = WalletOptions()
    walletOptions.dust = !options.noDust
    walletOptions.network = options.network
    walletOptions.unshielded = options.unshielded
    var at: Int64?
    if let text = options.at {
        if let ms = Int64(text) { at = ms } else {
            do { at = try millisecondsOf(iso: text) } catch { fail("--at is a time such as 2026-12-01T01:42:30.123Z, or milliseconds since 1970") }
        }
    }
    if options.genesis != "any" { walletOptions.sync.expectedGenesis = options.genesis }
    if let date = options.startDate {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        guard let day = formatter.date(from: date) else { fail("--start-date is a date YYYY-MM-DD") }
        walletOptions.sync.startDate = Int(day.timeIntervalSince1970)
    }
    if let padding = options.padding { walletOptions.sync.padding = Padding(rawValue: padding)! } else if options.short { walletOptions.sync.padding = .none }
    walletOptions.sync.maxCalls = options.calls
    let cpu = CoreScanner(threads: options.scanThreads)
    var scanner: UmbraWallet.Scanner = cpu
    if options.scan == "metal" {
        let metal = MetalScan(cpu: cpu)
        let setup = await metal.prepare()
        FileHandle.standardOutput.write(Data("scan: \(setup.text)\n".utf8))
        scanner = metal
    }
    let wallet: Wallet
    do {
        let storage: Storage = try options.storage.map { try FileStorage(root: URL(fileURLWithPath: $0, isDirectory: true)) } ?? MemoryStorage()
        wallet = try Wallet.open(server: options.server, secret: secret, options: walletOptions, storage: storage, scanner: scanner)
    } catch {
        fail("the wallet did not open: \(describeError(error))")
    }
    var reports: [SyncReport] = []
    var failed = false
    for i in 0..<options.syncs {
        if i > 0 && options.wait > 0 { try? await Task.sleep(nanoseconds: UInt64(options.wait) * 1_000_000_000) }
        guard let report = try? await wallet.sync() else { fail("the sync was cancelled") }
        reports.append(report)
        printReport(report)
        failed = failed || report.error != nil
    }
    if options.history && !failed {
        let report = await wallet.readSpendPlaces()
        reports.append(report)
        printReport(report)
        failed = failed || report.error != nil
    }
    var followed = ""
    if options.follow > 0 && !failed {
        let owner = FollowOwner(wallet, wallet.follow())
        let loop = Task { await owner.run() }
        try? await Task.sleep(nanoseconds: UInt64(options.follow) * 1_000_000_000)
        let socket = await owner.view()
        let works = await owner.works
        await owner.stop()
        await loop.value
        followed = "\nfollowed for \(options.follow) s: \(socket.frames) frames, \(socket.gaps) gaps, \(socket.tailReads) updates while down, "
            + "\(socket.steps) to get in step, \(works) pieces of work, \(wallet.unshieldedReads) reads of the unshielded routes; heights "
            + "\(socket.shieldedHeight.map(String.init) ?? "-")/\(socket.dustHeight.map(String.init) ?? "-")/"
            + "\(socket.unshieldedHeight.map(String.init) ?? "-"), unshielded topic \(socket.unshieldedTopic.rawValue)\n"
    }
    let view: WalletView
    do {
        view = try at.map { try wallet.view(at: $0) } ?? wallet.view()
    } catch {
        fail("the view could not be made: \(describeError(error))")
    }
    var out = followed
    if view.served.shielded == false {
        out += "\nshielded: unavailable, the server does not serve mod-shielded\n"
    } else {
        out += "\nshielded at height \(view.shieldedHeight.map(String.init) ?? "null"): \(view.coins.count) coins "
            + "(\(view.coins.filter(\.spent).count) spent), \(view.pending) candidates pending\n"
    }
    for b in view.balances { out += "  \(b.type)  \(b.value)\n" }
    if let d = view.dust {
        if view.served.dust == false {
            out += "dust: unavailable, the server does not serve mod-dust\n"
        } else {
            out += "dust at height \(d.height.map(String.init) ?? "null"): \(d.chains.count) chains, balance \(d.balance) specks at \(d.at), "
                + "\(d.pending) candidates pending\n"
        }
    }
    // The web wallet's line (`scripts/headless-sync.ts`), so the two outputs compare.
    if let u = view.unshielded {
        if u.served == false {
            out += "unshielded: the server does not serve mod-unshielded\n"
        } else {
            out += "unshielded at height \(u.height.map(String.init) ?? "null"): \(u.outputs.count) outputs (\(u.outputs.filter(\.spent).count) spent), "
                + "topic \(u.topic.rawValue)\(u.problem.map { "  FAILED: \($0)" } ?? "")\n"
        }
        for b in u.balances { out += "  \(b.type)  \(b.value)\n" }
    }
    if let path = options.out {
        let url = URL(fileURLWithPath: path)
        let json = JSONValue.object([("view", view.json), ("reports", .array(reports.map(\.json)))])
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((json.indentedText(spaces: 2) + "\n").utf8).write(to: url)
            out += "written \(path)\n"
        } catch {
            fail("--out could not be written: \(error)")
        }
    }
    FileHandle.standardOutput.write(Data(out.utf8))
    if !options.drafts.isEmpty && !failed {
        guard let to = options.to, let path = options.draftOut else { fail("--draft needs --to and --draft-out") }
        if !drafts(wallet, to: to, now: options.now ?? UInt64(currentMilliseconds() / 1000), out: path) { return 1 }
    }
    return failed ? 1 : 0
}

// MARK: - Drafts of transfers, for the comparison with the web wallet

/// A refusal's message alone, as the web wallet's `(error as Error).message`.
func messageOf(_ error: Error) -> String {
    switch error {
    case let e as WalletError: return e.message
    case let PsError.Failed(reason): return reason
    case let e as CustomStringConvertible: return e.description
    default: return "\(error)"
    }
}

func decimalCompare(_ a: String, _ b: String) -> Int {
    let x = a.drop { $0 == "0" }, y = b.drop { $0 == "0" }
    if x.count != y.count { return x.count < y.count ? -1 : 1 }
    return x == y ? 0 : (x < y ? -1 : 1)
}

func decimalAdd(_ a: String, _ b: String) -> String {
    let x = Array(a.utf8.reversed()), y = Array(b.utf8.reversed())
    var out: [UInt8] = []
    var carry = 0
    for i in 0..<max(x.count, y.count) {
        let s = (i < x.count ? Int(x[i]) - 48 : 0) + (i < y.count ? Int(y[i]) - 48 : 0) + carry
        out.append(UInt8(48 + s % 10))
        carry = s / 10
    }
    if carry > 0 { out.append(UInt8(48 + carry)) }
    return String(decoding: out.reversed(), as: UTF8.self)
}

/// `a − 1` for a decimal `a` of at least 1.
func decimalLessOne(_ a: String) -> String {
    var digits = Array(a.utf8)
    var i = digits.count - 1
    while i >= 0 {
        if digits[i] > UInt8(ascii: "0") { digits[i] -= 1; break }
        digits[i] = UInt8(ascii: "9")
        i -= 1
    }
    let text = String(decoding: digits, as: UTF8.self).drop { $0 == "0" }
    return text.isEmpty ? "0" : String(text)
}

/// Cases picked from the coins that can be spent now, for the token with the most of them and for one more token when
/// there is one: the smallest coin's value (one coin, no change); one less than the second smallest coin's value, when
/// that is more than the smallest's (one coin and change); one more than the largest coin's value, when the coins hold
/// it (two coins or more, and change); the coins' total, with at most 8 coins (every coin, no change); one more than
/// the total (refused).
func autoDrafts(_ wallet: Wallet) -> [(type: String, amount: String)] {
    var types: [(type: String, coins: [WalletCoin])] = []
    for type in Set(wallet.shielded.state.coins.map { (c: WalletCoin) in c.type }).sorted() {
        let coins = spendable(wallet.shielded, type: type)
        if !coins.isEmpty { types.append((type, coins)) }
    }
    types.sort { (a: (type: String, coins: [WalletCoin]), b: (type: String, coins: [WalletCoin])) -> Bool in
        a.coins.count != b.coins.count ? a.coins.count > b.coins.count : a.type < b.type
    }
    var cases: [(type: String, amount: String)] = []
    for (type, coins) in types.prefix(2) {
        let values: [String] = coins.map { (c: WalletCoin) in c.value }.sorted { decimalCompare($0, $1) < 0 }
        let total = values.reduce("0", decimalAdd)
        cases.append((type, values[0]))
        if values.count > 1 && decimalCompare(values[1], values[0]) > 0 { cases.append((type, decimalLessOne(values[1]))) }
        let overLargest = decimalAdd(values[values.count - 1], "1")
        if decimalCompare(overLargest, total) <= 0 { cases.append((type, overLargest)) }
        if values.count <= 8 { cases.append((type, total)) }
        cases.append((type, decimalAdd(total, "1")))
    }
    return cases
}

/// Drafts each case of `--draft` and writes the inputs and reviews to `out`; false when the file could not be written.
func drafts(_ wallet: Wallet, to: String, now: UInt64, out path: String) -> Bool {
    var cases: [(type: String, amount: String)] = []
    for spec in options.drafts {
        if spec == "auto" {
            cases += autoDrafts(wallet)
        } else {
            let parts = spec.split(separator: ":")
            cases.append((String(parts[0]), String(parts[1])))
        }
    }
    var results: [JSONValue] = []
    var text = "\ndrafts at \(now) to \(to):\n"
    for (type, amount) in cases {
        var fields: [(String, JSONValue)] = [
            ("request", .object([("type", .string(type)), ("amount", .string(amount)), ("to", .string(to))])),
            ("spendable", .array(spendable(wallet.shielded, type: type).map { .number(JSONNumber($0.position)) })),
        ]
        do {
            let request = TransferRequest(tokenType: Data(try Bytes.fromHex(type, length: 32)), amount: amount, to: to)
            let inputs = try wallet.transferInputs(request, now: now)
            let drafted = try draftTransfer(keys: wallet.keys, inputs: inputs)
            let size = drafted.size
            drafted.clear()
            fields += [("inputs", inputs.json), ("review", drafted.review.json), ("transactionBytes", .number(JSONNumber(size))), ("error", .null)]
            text += "  \(type.prefix(8))… \(amount): \(inputs.coins.count) coin(s), change \(drafted.review.change ?? "none"), fee \(drafted.review.fee) "
                + "in \(drafted.review.feeRounds) passes from chains \(drafted.review.feeChains.map { "\($0.chain)" }.joined(separator: ", ")); "
                + "unproved transaction \(size) bytes (not kept)\n"
        } catch {
            fields.append(("error", .string(messageOf(error))))
            text += "  \(type.prefix(8))… \(amount): refused: \(messageOf(error))\n"
        }
        results.append(.object(fields))
    }
    let hex = wallet.parameters?["parameters"]?.string.map { $0.hasPrefix("0x") ? String($0.dropFirst(2)) : $0 }
    let json = JSONValue.object([
        ("side", .string("umbra-sync")), ("network", .string(wallet.network)), ("now", .number(JSONNumber(text: String(now)))),
        ("shieldedHeight", wallet.shielded.state.manifest.map { .number(JSONNumber($0.height)) } ?? .null),
        ("dustHeight", wallet.dust?.state.manifest.map { .number(JSONNumber($0.height)) } ?? .null),
        ("ledgerParameters", hex.map { .string($0) } ?? .null),
        ("cases", .array(results)),
    ])
    let url = URL(fileURLWithPath: path)
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((json.indentedText(spaces: 1) + "\n").utf8).write(to: url)
    } catch {
        FileHandle.standardError.write(Data("--draft-out could not be written: \(error)\n".utf8))
        return false
    }
    FileHandle.standardOutput.write(Data((text + "written \(path)\n").utf8))
    return true
}

let semaphore = DispatchSemaphore(value: 0)
var status: Int32 = 0
Task {
    status = await run()
    semaphore.signal()
}
semaphore.wait()
exit(status)
