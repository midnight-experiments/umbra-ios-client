// A dApp's circuits (spec 00099, Part 4), as the web wallet's `getProvingProvider`, `check` and `prove` answer them
// (`src/connector/service.ts`): a proving provider stands for the page's key material provider; `check` and `prove`
// ask the page, through it, for the pieces of a key location the document does not hold yet (the ZKIR to check; the
// ZKIR, the prover key and the verifier key to prove), once per document, and keep them in memory for that document
// alone. The Rust library checks and proves with them (`checkCircuit`, `proveCircuit`; ZKIR v2 or v3 by its header),
// with the parameters of the circuit's size fetched from Config's material source when the device lacks them and
// checked by hash (`parametersFile`).
//
// The page's material is never used for the wallet's own circuits: for one of the wallet's key locations nothing is
// asked of the page and the wallet's own material is used, and the library refuses page material for them. The
// wallet's unproved transactions never pass through here. Limits: the library's on a circuit's rows and each piece's
// size, 64 MiB of a page's material held at once, 4 of a page's circuits worked on at a time, and the memory a proof of
// the circuit's size needs. A piece's size is checked in the page before it crosses, one ask at a time, so a piece
// over the limits is refused with its size before the app holds any of it.

import Foundation
import PsClient
import UmbraClient
import UmbraWallet

/// The most of a page's key material a document holds at once.
let dappMaterialLimit = 64 << 20
/// The most of a page's circuits checked or proved at once.
let dappCircuitsAtOnce = 4

/// The pieces of key material, as the refusals name them.
private let pieceNames = ["getZKIR": "ZKIR", "getProverKey": "prover key", "getVerifierKey": "verifier key"]

/// A preimage the page gave, handed to the prover as its request's bytes.
final class PageBytes: UnprovedTransaction {
    private var bytes: Data
    private let lock = NSLock()

    init(_ bytes: Data) { self.bytes = bytes }

    func withTransaction<T>(_ body: (Data) throws -> T) throws -> T {
        try lock.withLock {
            if bytes.isEmpty { throw WalletError("the preimage was cleared") }
            return try body(bytes)
        }
    }

    func clear() { lock.withLock { bytes = Data() } }
}

extension DappSession {
    /// A proving provider standing for the page's key material provider: its handle. No approval: it reveals nothing.
    func getProvingProvider(_ call: ConnectorCall) throws -> PageValue {
        guard let handle = call.arg(0)["keyMaterial"]?.string, ConnectorAPI.isHandle(handle) else {
            throw ConnectorError(.invalidRequest, "a key material handle must be a short text")
        }
        let provider = "pp-\(nextProvider)"
        nextProvider += 1
        providers[provider] = handle
        return .object(["provingProvider": .string(provider)])
    }

    /// The transcript checks of a proof's input: one entry per transcript operation, from the circuit's ZKIR.
    func check(_ call: ConnectorCall, _ connection: DappConnection) async throws -> PageValue {
        let c = try circuitCall(call)
        let mine = epoch
        try takeCircuitTurn()
        defer { giveCircuitTurn(mine) }
        let own = isWalletCircuit(keyLocation: c.location)
        let ir: Data? = own ? nil : try await piece(c, "getZKIR", mine)
        let material = try own ? walletMaterial() : ProvingMaterial(files: [])
        let checked: [UInt64?]
        do {
            checked = try await Task.detached { try checkCircuit(preimage: c.preimage, keyLocation: c.location, ir: ir, material: material) }.value
        } catch {
            throw ConnectorError(.invalidRequest, clause(Prover.reason(error)))
        }
        try stillCurrent(mine)
        return .array(checked.map { $0.map { .bigint(String($0)) } ?? .undefined })
    }

    /// A proof of any key location, as the ledger's tagged `proof`; `overwriteBindingInput` is a bigint or absent.
    func prove(_ call: ConnectorCall, _ connection: DappConnection) async throws -> PageValue {
        let c = try circuitCall(call)
        let binding: String?
        switch call.arg(3) {
        case .undefined: binding = nil
        case let .bigint(text): binding = text
        default: throw ConnectorError(.invalidRequest, "overwriteBindingInput is a bigint or absent")
        }
        guard let prover else { throw ConnectorError(.disconnected, "the wallet closed") }
        let mine = epoch
        try takeCircuitTurn()
        defer { giveCircuitTurn(mine) }
        let own = isWalletCircuit(keyLocation: c.location)
        let circuit: CircuitMaterial?
        let material: ProvingMaterial
        let needed: UInt64
        if own {
            circuit = nil
            material = try walletMaterial()
            needed = Prover.neededMemory
        } else {
            let ir = try await piece(c, "getZKIR", mine)
            let proverKey = try await piece(c, "getProverKey", mine)
            let verifierKey = try await piece(c, "getVerifierKey", mine)
            let rows: UInt8
            do {
                rows = try circuitRows(ir: ir)
            } catch {
                throw ConnectorError(.invalidRequest, clause(Prover.reason(error)))
            }
            material = try await parameters(rows: rows)
            circuit = CircuitMaterial(ir: ir, proverKey: proverKey, verifierKey: verifierKey)
            // The wallet's own proofs (2^15 rows at most) need `Prover.neededMemory`; a smaller circuit, less.
            needed = max(64 << 20, Prover.neededMemory >> UInt64(15 - min(rows, 15)))
        }
        try stillCurrent(mine)
        let location = c.location
        let id = prover.proveForDapp(PageBytes(c.preimage), label: "a dApp's circuit \(location)",
                                     prove: { preimage, threads in
                                         try proveCircuit(preimage: preimage, keyLocation: location, overwriteBindingInput: binding, circuit: circuit,
                                                          material: material, threads: threads)
                                     },
                                     hash: { _ in "" }, neededMemory: needed, proofs: nil)
        proving.insert(id)
        let ended = await prover.ended(id)
        proving.remove(id)
        try stillCurrent(mine)
        guard let ended, ended.state == .done, let proof = ended.proved else {
            throw ConnectorError(.internalError, "the proof of \(location) failed: \(clause(ended?.error ?? "the prover gave no result"))")
        }
        return .bytes(proof)
    }

    // MARK: - the steps

    /// A check's or a proof's arguments, checked: the proving provider is one this document got.
    private func circuitCall(_ call: ConnectorCall) throws -> (provider: String, preimage: Data, location: String) {
        let given = call.arg(0)
        guard let provider = given.string, providers[provider] != nil else {
            throw ConnectorError(.invalidRequest, "\(given.text) is not a proving provider this page got from the wallet")
        }
        guard let preimage = call.arg(1).bytes else { throw ConnectorError(.invalidRequest, "a proof's input is a serialized preimage, a Uint8Array") }
        guard let location = call.arg(2).string, !location.isEmpty else { throw ConnectorError(.invalidRequest, "a key location is a text") }
        let limit = circuitLimits().preimageBytes
        if UInt64(preimage.count) > limit {
            throw ConnectorError(.invalidRequest, "the preimage for \(location) is \(int(preimage.count)) bytes, over the wallet's limit of \(int(Int(limit)))")
        }
        return (provider, preimage, location)
    }

    private func takeCircuitTurn() throws {
        if circuitsOutstanding >= dappCircuitsAtOnce {
            throw ConnectorError(.invalidRequest, "the wallet works on at most \(dappCircuitsAtOnce) of a page's circuits at a time: ask again when one ends")
        }
        circuitsOutstanding += 1
    }

    private func giveCircuitTurn(_ mine: Int) {
        // A document that ended counted its circuits from zero again.
        if mine == epoch { circuitsOutstanding = max(0, circuitsOutstanding - 1) }
    }

    /// The wallet's own proving material, for one of its own key locations.
    private func walletMaterial() throws -> ProvingMaterial {
        guard let prover else { throw ConnectorError(.disconnected, "the wallet closed") }
        do {
            return try prover.walletMaterial()
        } catch {
            throw ConnectorError(.internalError, clause(Prover.reason(error)))
        }
    }

    /// A piece of the page's key material for a key location: asked of the page once per document, kept for it alone.
    private func piece(_ c: (provider: String, preimage: Data, location: String), _ piece: String, _ mine: Int) async throws -> Data {
        let key = "\(c.provider)\n\(c.location)\n\(piece)"
        if let held = material[key] { return held }
        let task: Task<Data, Error>
        if let asked = materialAsked[key] {
            task = asked
        } else {
            let handle = providers[c.provider] ?? ""
            let location = c.location
            task = Task { try await self.fetch(key: key, handle: handle, piece: piece, location: location, mine: mine) }
            materialAsked[key] = task
        }
        let bytes: Data
        do {
            bytes = try await task.value
        } catch {
            if mine == epoch { materialAsked[key] = nil }
            throw error
        }
        try stillCurrent(mine)
        materialAsked[key] = nil
        return bytes
    }

    /// Asks the page for a piece in this document's turn and keeps it: the page refuses to send one over the room the
    /// limits leave (the piece's own limit, and what the document holds already), and says its size.
    private func fetch(key: String, handle: String, piece: String, location: String, mine: Int) async throws -> Data {
        let turn = try await asking.take()
        defer { asking.give(turn) }
        try stillCurrent(mine)
        if let held = material[key] { return held }
        let limits = circuitLimits()
        let limit = Int(piece == "getZKIR" ? limits.irBytes : piece == "getProverKey" ? limits.proverKeyBytes : limits.verifierKeyBytes)
        let name = pieceNames[piece] ?? piece
        let held = material.values.reduce(0) { $0 + $1.count }
        let over = { (size: Int) -> ConnectorError in
            size > limit
                ? ConnectorError(.invalidRequest, "the dApp's \(name) for \(location) is \(int(size)) bytes, over the wallet's limit of \(int(limit))")
                : ConnectorError(.invalidRequest, "the dApp's key material held for this page would pass the wallet's limit of \(int(dappMaterialLimit)) bytes "
                    + "with the \(name) for \(location) (\(int(size)) bytes)")
        }
        let bytes = try await ask(handle: handle, piece: piece, location: location, max: max(0, min(limit, dappMaterialLimit - held)), over: over)
        try stillCurrent(mine)
        material[key] = bytes
        return bytes
    }

    /// Asks the page's key material provider through the injected script, with this document's token. The script
    /// sends no piece over `max` bytes, only its size, which `over` turns into the refusal.
    private func ask(handle: String, piece: String, location: String, max: Int, over: (Int) -> ConnectorError) async throws -> Data {
        let name = pieceNames[piece] ?? piece
        guard let webView, let token = gate.document?.token else {
            throw ConnectorError(.disconnected, "the page loaded again or moved while the call waited: connect again")
        }
        let answer: Any?
        do {
            answer = try await webView.callAsyncJavaScript("return await window.\(ConnectorScript.ask)(t, h, c, l, m);",
                                                           arguments: ["t": token, "h": handle, "c": piece, "l": location, "m": max], in: nil, contentWorld: .page)
        } catch {
            throw ConnectorError(.invalidRequest, "the dApp's key material provider gave no \(name) for \(location): \(error.localizedDescription)")
        }
        guard let reply = answer as? [String: Any] else {
            throw ConnectorError(.invalidRequest, "the dApp's key material provider gave no \(name) for \(location): no answer")
        }
        if let size = reply["size"] as? Int { throw over(size) }
        guard reply["ok"] as? Bool == true, let text = reply["bytes"] as? String else {
            throw ConnectorError(.invalidRequest, "the dApp's key material provider gave no \(name) for \(location): \(reply["reason"] as? String ?? "no bytes")")
        }
        // Base64 of `max` bytes at most, before it is decoded.
        if text.utf8.count > (max + 2) / 3 * 4 { throw over(text.utf8.count / 4 * 3) }
        guard let bytes = Data(base64Encoded: text) else {
            throw ConnectorError(.invalidRequest, "the dApp's key material provider gave no \(name) for \(location): its bytes do not read")
        }
        if bytes.count > max { throw over(bytes.count) }
        return bytes
    }

    /// The parameters of a circuit of 2^`rows` rows, from this device or downloaded from Config's material source and
    /// checked by hash; one at a time, since the files share a folder and its record of where each came from.
    private func parameters(rows: UInt8) async throws -> ProvingMaterial {
        guard let source = app?.config.materialSource else { throw ConnectorError(.disconnected, "the wallet closed") }
        let turn = try await Self.parametersTurn.take()
        defer { Self.parametersTurn.give(turn) }
        do {
            let file = try parametersFile(rows: rows)
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let store = try MaterialStore(folder: base.appendingPathComponent("CircuitParameters", isDirectory: true), files: [file])
            if !store.complete { try await store.download(from: source) }
            return try await Task.detached { try store.material() }.value
        } catch {
            throw ConnectorError(.internalError, "the parameters of a circuit of 2^\(rows) rows could not be had: \(clause(Prover.reason(error)))")
        }
    }
}
