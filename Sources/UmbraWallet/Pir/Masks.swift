// The masks a wallet keeps of a module's tables, by name, table and column block, between syncs: the masks cache. A
// table's masks file is put together from them when a call needs it (`MasksFile.file` of UmbraClient). Ported from the
// web wallet's `MaskStore` (`src/pir/reader.ts`); the masks file itself is UmbraClient's `IpirSp/MasksFile.swift`.

import UmbraClient

/// The masks a wallet holds of one module's tables, by `name/table/block`.
public typealias MaskStore = [String: [UInt8]]

/// The key of one column block's masks in a `MaskStore`.
public func maskKey(_ name: String, _ table: Int, _ block: Int) -> String { "\(name)/\(table)/\(block)" }

/// Bytes of one column block's masks under `ipir-sp-1`: two masks of 2,048 words of 29 bits.
public let blockMasksBytes = MasksFile.blockMasksBytes

extension Dictionary where Key == String, Value == [UInt8] {
    /// Bytes held in all.
    var heldBytes: Int { values.reduce(0) { $0 + $1.count } }
}
