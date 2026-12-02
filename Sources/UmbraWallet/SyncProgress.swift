// How far a first sync has come, for a screen that has nothing else to show while it runs: the phases a first sync runs
// in their order (the meter's names, as `syncShielded`, `syncDust` and `Wallet.sync` start them), the share of them
// finished, and the phase under way in words a person reads. A wallet with no Dust half (opened from a Zswap seed, or
// with Dust off) runs no Dust phase, and none is counted. A phase that is not in the list keeps the place of the phase
// it belongs to: the manifest a first sync reads for its genesis and the date map take the files' (they are read
// before them), the files brought to the manifest's counts take the manifest's, and the scan of what they brought is
// the scan's again; `notBehind` keeps the share from going back then, or when a sync starts again.

import Foundation

public struct SyncProgress: Equatable, Sendable {
    /// The phases finished, of `total`.
    public let done: Int
    /// The phases this sync runs.
    public let total: Int
    /// The phase under way, in words; "Starting" before the first.
    public let step: String

    /// The phases finished over the phases of the sync, from 0 to 1.
    public var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }

    public static let shieldedPhases = [
        "shielded · files", "shielded · scan", "shielded · manifest", "shielded · masks", "shielded · read coins",
        "shielded · spends", "shielded · paths", "shielded · save",
    ]
    public static let dustPhases = [
        "dust · files", "dust · scan", "dust · manifest", "dust · masks", "dust · read first coins", "dust · walk",
        "dust · check chains", "dust · generation paths", "dust · save",
    ]

    /// The phases a first sync runs, in order: the shielded half, the Dust half when the wallet has one, the parameters.
    public static func phases(dust: Bool) -> [String] {
        shieldedPhases + (dust ? dustPhases : []) + ["parameters"]
    }

    /// The phases that are not in the list, and the phase whose place each takes.
    static let places = [
        "shielded · genesis": "shielded · files",
        "shielded · date map": "shielded · files",
        "shielded · files to the manifest": "shielded · manifest",
        "dust · genesis": "dust · files",
        "dust · date map": "dust · files",
        "dust · files to the manifest": "dust · manifest",
    ]

    /// Before a sync's first phase.
    public static func starting(dust: Bool) -> SyncProgress {
        SyncProgress(done: 0, total: phases(dust: dust).count, step: "Starting")
    }

    public init(done: Int, total: Int, step: String) {
        self.done = done
        self.total = total
        self.step = step
    }

    /// Where a sync whose phases so far are `phases` (in the order they started, the last one under way unless its
    /// time is set) has come.
    public init(phases: [PhaseCost], dust: Bool) {
        let list = Self.phases(dust: dust)
        total = list.count
        guard let last = phases.last else {
            done = 0
            step = "Starting"
            return
        }
        step = Self.words(last.phase)
        // The last phase of the list that the sync has reached: the one under way, or the last known one before it.
        for i in phases.indices.reversed() {
            let phase = phases[i]
            if let place = list.firstIndex(of: phase.phase) {
                // The last phase, ended with no other started after it (at the sync's end): it is finished too.
                done = place + (i == phases.count - 1 && phase.ms > 0 ? 1 : 0)
                return
            }
            if let stands = Self.places[phase.phase], let place = list.firstIndex(of: stands) {
                done = place
                return
            }
        }
        done = 0
    }

    /// This progress, never behind `earlier`: a bar that only moves forward.
    public func notBehind(_ earlier: SyncProgress?) -> SyncProgress {
        guard let earlier, earlier.total == total, earlier.done > done else { return self }
        return SyncProgress(done: earlier.done, total: total, step: step)
    }

    /// A phase in the words a person reads; a phase not known here by its own name.
    public static func words(_ phase: String) -> String {
        switch phase {
        case "shielded · genesis": return "Asking the server which chain it serves"
        case "shielded · manifest": return "Asking the server what it holds"
        case "shielded · files to the manifest": return "Reading the files to the server's height"
        case "shielded · date map": return "Finding where the start date begins"
        case "shielded · files": return "Reading the commitments file"
        case "shielded · scan": return "Scanning for this wallet's coins"
        case "shielded · masks": return "Preparing the private reads"
        case "shielded · read coins": return "Reading the coins"
        case "shielded · spends": return "Finding the coins that were spent"
        case "shielded · paths": return "Reading the coins' paths in the tree"
        case "shielded · save": return "Saving the coins"
        case "dust · genesis": return "Asking the server which chain and era its Dust is of"
        case "dust · manifest": return "Asking the server what it holds of the Dust"
        case "dust · files to the manifest": return "Reading the Dust files to the server's height"
        case "dust · date map": return "Finding where the start date begins in the Dust"
        case "dust · files": return "Reading the Dust files"
        case "dust · scan": return "Finding this wallet's Dust"
        case "dust · masks": return "Preparing the private reads of the Dust"
        case "dust · read first coins": return "Reading the Dust's first coins"
        case "dust · walk": return "Following the Dust chains"
        case "dust · check chains": return "Checking the Dust chains"
        case "dust · generation paths": return "Reading the Dust's paths in the tree"
        case "dust · save": return "Saving the Dust"
        case "parameters": return "Reading the ledger's parameters"
        default: return phase
        }
    }
}
