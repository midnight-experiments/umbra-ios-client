// What the Config screen holds: the three addresses, the network and the genesis expected, the start date, the scan of
// the commitments file (Metal or the CPU), the padding of the PIR calls, whether synced data is kept on the device, and
// the following of new heights. Nothing of it is
// secret; it is kept in the app's user defaults as one JSON value, as the web wallet keeps its configuration in the
// browser's local storage (`src/ui/main.ts`, `loadConfig`).
//
// The default addresses come from the app's Info.plist (`UmbraDefaultServer`, `UmbraDefaultProver`,
// `UmbraDefaultNode`, set in `project.yml`), as the web wallet's come from the addresses its dev server was started
// with: the public Preprod servers over TLS, which a phone reaches, and no proof server, as the app does not send.
// Config's Preprod choice offers two UmbraDB servers, one tap each (`UmbraPublicServer`, `UmbraLocalServer`): the
// public one, and this Mac's at 127.0.0.1, which the simulator reaches and a phone does not.

import Foundation
import UmbraWallet

/// A string of the app's Info.plist, trimmed; empty when it is absent.
func infoString(_ key: String) -> String {
    ((Bundle.main.infoDictionary ?? [:])[key] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
}

/// One of the UmbraDB servers of Preprod that Config offers in one tap.
struct ServerChoice: Identifiable {
    let key: String
    let label: String
    let server: String
    /// What Config says under the choice while it is the one in the field.
    let text: String
    var id: String { key }
}

/// The public Preprod server first (the default), then this Mac's.
let serverChoices: [ServerChoice] = [
    ServerChoice(key: "public", label: "Public", server: infoString("UmbraPublicServer"),
                 text: "The public Preprod server, over TLS: a phone reaches it. Someone else runs it, and sees what any UmbraDB server sees "
                     + "(Details says what)."),
    ServerChoice(key: "local", label: "This Mac", server: infoString("UmbraLocalServer"),
                 text: "The UmbraDB server on this Mac: the simulator reaches it at 127.0.0.1; a phone cannot."),
]

/// The choice whose address `server` is, ignoring a trailing slash; nil for an address typed.
func serverChoice(of server: String) -> ServerChoice? {
    func bare(_ s: String) -> String {
        var r = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while r.hasSuffix("/") { r.removeLast() }
        return r
    }
    return serverChoices.first { !$0.server.isEmpty && bare($0.server) == bare(server) }
}

/// The networks the app knows: the address prefix, and the genesis a manifest must name (empty: the server's is taken).
let networks: [(key: String, label: String, genesis: String)] = [
    ("preprod", "Preprod", preprodGenesis),
    ("preview", "Preview", ""),
    ("mainnet", "Mainnet", ""),
    ("undeployed", "Undeployed (local)", ""),
]

func networkLabel(_ key: String) -> String {
    networks.first { $0.key == key }?.label ?? key
}

/// The padding policies, each with what it does, in the web wallet's words.
let paddingTexts: [(padding: Padding, text: String)] = [
    (.full, "Always 32 requests. The server learns nothing from sizes"),
    (.pad8, "8 when 8 or fewer rows are read, 32 otherwise"),
    (.pad4, "4, 16 or 32"),
    (.pow2, "The next power of two, at least 1. The server cannot tell 0 rows from 1"),
    (.none, "No padding, and no call with nothing to read. The server learns the exact counts"),
]

/// The scans Config offers, each with what it does, as the web wallet's choice between WebGPU and the CPU's threads.
let scannerTexts: [(key: String, label: String, text: String)] = [
    ("metal", "Metal", "The GPU through Metal, after a known scan passed on it; the CPU's cores when it cannot be used (no Metal, a failed "
        + "check, the app not in the foreground), with the reason in Details."),
    ("cpu", "CPU", "The CPU's cores only."),
]

struct AppConfig: Codable, Equatable {
    var server: String
    var network: String
    var genesis: String
    /// The wallet's start date, `YYYY-MM-DD`; empty reads every file from its start.
    var startDate: String
    var padding: String
    /// The scan of the commitments file: `metal` (the GPU, the CPU's cores without it) or `cpu`.
    var scanner: String
    var persist: Bool
    var follow: Bool
    /// The delay, in blocks, between finding something of the wallet's in the files (a topic message, the files' tails)
    /// and reading it privately in an incremental update; 0, the default, reads it at once. It replaced the setting for a
    /// sync every N heights, whose saved value is not read.
    var delay: Int
    /// The proof server a transfer would be proved at, and the node it would be submitted to.
    var prover: String
    var node: String
    /// Where the prover's proving material is downloaded from (Details, Prover).
    var materialSource: String = MaterialStore.defaultSource

    static var defaults: AppConfig {
        AppConfig(server: infoString("UmbraDefaultServer"), network: "preprod", genesis: preprodGenesis, startDate: "", padding: Padding.pow2.rawValue,
                  scanner: "metal", persist: true, follow: true, delay: 0, prover: infoString("UmbraDefaultProver"), node: infoString("UmbraDefaultNode"))
    }

    private static let key = "umbra-wallet-config"

    /// The configuration kept, over the defaults for any field it lacks.
    static func load() -> AppConfig {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return defaults }
        var merged = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)) as? [String: Any]) ?? [:]
        merged.merge(stored) { _, new in new }
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged),
              let config = try? JSONDecoder().decode(AppConfig.self, from: mergedData) else { return defaults }
        return config
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    static func removeSaved() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// The wallet's options as this configuration gives them (`walletOptions` of the web wallet's page).
    var walletOptions: WalletOptions {
        var o = WalletOptions()
        o.network = network
        let g = genesis.trimmingCharacters(in: .whitespaces)
        o.sync.expectedGenesis = g.isEmpty ? nil : g
        o.sync.startDate = startSeconds
        o.sync.padding = Padding(rawValue: padding) ?? .pow2
        o.sync.maxCalls = 4
        o.readDelay = Swift.max(0, delay)
        let p = prover.trimmingCharacters(in: .whitespaces), n = node.trimmingCharacters(in: .whitespaces)
        o.prover = p.isEmpty ? nil : p
        o.node = n.isEmpty ? nil : n
        return o
    }

    /// The start date as seconds since 1970 at midnight UTC; nil when none is set.
    var startSeconds: Int? {
        guard !startDate.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: startDate).map { Int($0.timeIntervalSince1970) }
    }

    var serverTrimmed: String { server.trimmingCharacters(in: .whitespacesAndNewlines) }
}
