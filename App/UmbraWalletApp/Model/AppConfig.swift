// What the Config screen holds: the UmbraDB server's and the Midnight node's addresses, the network and the genesis
// expected, the start date, the scan of the commitments file (Metal or the CPU), the padding of the PIR calls, whether
// synced data is kept on the device, and the following of new heights; and, set on the Wallet screen, whether the
// wallet reads its unshielded tokens. Nothing of it is secret; it is kept in the app's
// user defaults as one JSON value, as the web wallet keeps its configuration in the browser's local storage
// (`src/ui/main.ts`, `loadConfig`).
//
// The default addresses come from the app's Info.plist (`UmbraDefaultServer`, `UmbraDefaultNode`, set in `project.yml`),
// as the web wallet's come from the addresses its dev server was started with: the public Preprod servers over TLS,
// which a phone reaches. A server of a developer's own is typed in Config, or given to a build as its default
// (`SERVER` of `scripts/run-device.sh`). There is no proof server: a transfer is proved on the device. A configuration
// saved by an earlier build, which held a proof server's address, loads as before; that key is not read.

import Foundation
import UmbraWallet

/// A string of the app's Info.plist, trimmed; empty when it is absent.
func infoString(_ key: String) -> String {
    ((Bundle.main.infoDictionary ?? [:])[key] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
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
    /// The Midnight node a transfer is submitted to.
    var node: String
    /// Where the prover's proving material is downloaded from (Details, Prover).
    var materialSource: String = MaterialStore.defaultSource
    /// Whether the wallet reads its unshielded outputs (`/unshielded/…`, the topic `unshielded.changes`): on from the
    /// first sync, until the switch of the Wallet screen's Unshielded tokens section turns it off. Each read names the
    /// wallet's unshielded address to the server. A configuration saved before the switch existed loads with it on.
    var unshielded: Bool = true

    static var defaults: AppConfig {
        AppConfig(server: infoString("UmbraDefaultServer"), network: "preprod", genesis: preprodGenesis, startDate: "", padding: Padding.pow2.rawValue,
                  scanner: "metal", persist: true, follow: true, delay: 0, node: infoString("UmbraDefaultNode"))
    }

    private static let key = "umbra-wallet-config"

    /// The configuration kept, over the defaults for any field it lacks; a key it no longer has (an earlier build's
    /// `prover`) is left unread.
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
        o.unshielded = unshielded
        let n = node.trimmingCharacters(in: .whitespaces)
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
