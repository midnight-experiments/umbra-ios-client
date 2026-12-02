// umbra-sync: one sync of a wallet on macOS, without the app, for tests and comparisons with the web wallet. Ported from
// the web wallet's `scripts/headless-sync.ts`, with the same options and the same `--out` JSON (`{ view, reports }`):
//
//   umbra-sync [--server URL] [--env NAME] [--syncs N] [--history] [--out FILE] [--genesis HEX|any]
//              [--start-date YYYY-MM-DD] [--calls N] [--padding full|pad8|pad4|pow2|none] [--short] [--no-dust]
//              [--storage DIR] [--scan metal|cpu] [--scan-threads N] [--at TIME]
//
// The mnemonic is read from the environment variable `--env` names (PSS_MNEMONIC_A by default) and handed to the
// Rust library in memory: it is never printed or written. The wallet's storage is in memory, so each run starts from
// nothing, unless `--storage` names a folder (files and one property list, nothing secret), from which a second run
// syncs incrementally. A wallet opened from a mnemonic syncs Dust unless `--no-dust` is given.
//
// `--scan` (not in `headless-sync.ts`) is where the commitments file is scanned: `metal` (the default, as the app's) on
// the Mac's GPU after its known scan passed, with the CPU's threads when it cannot be used (the reason is printed and
// the report names the scan that ran); `cpu` on the CPU's threads only. `--scan-threads` sets those threads.
//
// `--at` (not in `headless-sync.ts`) is the time the view values the Dust at, as `2026-12-01T01:42:30.123Z` or
// milliseconds since 1970; by default the time the view is made, as there. Two readings given the same time compare
// their balances exactly.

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

func run() async -> Int32 {
    var walletOptions = WalletOptions()
    walletOptions.dust = !options.noDust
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
        let report = await wallet.sync()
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
    let view: WalletView
    do {
        view = try at.map { try wallet.view(at: $0) } ?? wallet.view()
    } catch {
        fail("the view could not be made: \(describeError(error))")
    }
    var out = "\nshielded at height \(view.shieldedHeight.map(String.init) ?? "null"): \(view.coins.count) coins "
        + "(\(view.coins.filter(\.spent).count) spent), \(view.pending) candidates pending\n"
    for b in view.balances { out += "  \(b.type)  \(b.value)\n" }
    if let d = view.dust {
        out += "dust at height \(d.height.map(String.init) ?? "null"): \(d.chains.count) chains, balance \(d.balance) specks at \(d.at), "
            + "\(d.pending) candidates pending\n"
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
    return failed ? 1 : 0
}

let semaphore = DispatchSemaphore(value: 0)
var status: Int32 = 0
Task {
    status = await run()
    semaphore.signal()
}
semaphore.wait()
exit(status)
