// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The answer of the core's ledger parameters route, `GET /core-ledger-parameters/v1/parameters[?height=…]`
// (`docs/private-sync/common/parameters.md`): the parameters in force after a block. A wallet reads how long its paths
// stay valid (`shieldedRootTtl`, the Dust grace period) and the parameters it prices a transaction with. Integers are
// decimal digits in a string, the fee prices JSON numbers, `parameters` `0x` and lowercase hex of the ledger's tagged
// serialization, which only the ledger reads.

/// The fee prices, as the ledger package gives them (each a fixed-point number of the ledger, as a double).
public struct FeePrices: Hashable, Sendable {
    public let overallPrice: Double
    public let readFactor: Double
    public let computeFactor: Double
    public let blockUsageFactor: Double
    public let writeFactor: Double
}

/// The parameters route's answer.
public struct LedgerParametersAnswer: Hashable, Sendable {
    /// The block the parameters are in force after.
    public let height: UInt64
    /// The ledger parameter `global_ttl`, in seconds.
    public let globalTtl: UInt64
    /// How long a shielded path's root stays accepted after its block, in seconds: 3,600 under ledger 8, `global_ttl`
    /// from ledger 9 on.
    public let shieldedRootTtl: UInt64
    /// The Dust parameters.
    public let dust: DustParameters
    public let feePrices: FeePrices
    /// The whole parameters, the ledger's tagged serialization.
    public let parameters: [UInt8]

    /// The tag the serialization starts with: `midnight:ledger-parameters[v8]` under ledger 9, `[v5]` under ledger 8.
    public var parametersTag: String? {
        let prefix = Bytes.ascii("midnight:ledger-parameters[")
        guard parameters.starts(with: prefix), let close = parameters.firstIndex(of: UInt8(ascii: "]")),
              close + 1 < parameters.count, parameters[close + 1] == UInt8(ascii: ":") else { return nil }
        return String(decoding: parameters[0...close], as: UTF8.self)
    }

    /// Reads the route's JSON answer; throws a `RangeError` naming the first field that is not as the document gives it.
    public static func decode(_ json: JSONValue) throws -> LedgerParametersAnswer {
        func integer(_ value: JSONValue?, _ what: String) throws -> UInt64 {
            guard let text = value?.string, let number = UInt64(text), String(number) == text else {
                throw RangeError("\(what) is an integer as decimal digits in a string")
            }
            return number
        }
        func price(_ name: String) throws -> Double {
            guard let value = json["feePrices"]?[name]?.double, value.isFinite else { throw RangeError("feePrices.\(name) is a number") }
            return value
        }
        guard let hex = json["parameters"]?.string, hex.hasPrefix("0x"),
              hex.dropFirst(2).utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) })
        else { throw RangeError("parameters is 0x and lowercase hexadecimal") }
        let dust = json["dust"]
        return LedgerParametersAnswer(
            height: try integer(json["height"], "height"), globalTtl: try integer(json["globalTtl"], "globalTtl"),
            shieldedRootTtl: try integer(json["shieldedRootTtl"], "shieldedRootTtl"),
            dust: DustParameters(nightDustRatio: try integer(dust?["nightDustRatio"], "dust.nightDustRatio"),
                                 generationDecayRate: try integer(dust?["generationDecayRate"], "dust.generationDecayRate"),
                                 dustGracePeriodSeconds: try integer(dust?["dustGracePeriodSeconds"], "dust.dustGracePeriodSeconds")),
            feePrices: FeePrices(overallPrice: try price("overallPrice"), readFactor: try price("readFactor"), computeFactor: try price("computeFactor"),
                                 blockUsageFactor: try price("blockUsageFactor"), writeFactor: try price("writeFactor")),
            parameters: try Bytes.fromHex(String(hex.dropFirst(2))))
    }

    /// The answer as the route writes it.
    public var json: JSONValue {
        .object([
            ("height", .string(String(height))), ("globalTtl", .string(String(globalTtl))), ("shieldedRootTtl", .string(String(shieldedRootTtl))),
            ("dust", .object([("nightDustRatio", .string(String(dust.nightDustRatio))), ("generationDecayRate", .string(String(dust.generationDecayRate))),
                              ("dustGracePeriodSeconds", .string(String(dust.dustGracePeriodSeconds)))])),
            ("feePrices", .object([("overallPrice", .number(JSONNumber(feePrices.overallPrice))), ("readFactor", .number(JSONNumber(feePrices.readFactor))),
                                   ("computeFactor", .number(JSONNumber(feePrices.computeFactor))),
                                   ("blockUsageFactor", .number(JSONNumber(feePrices.blockUsageFactor))),
                                   ("writeFactor", .number(JSONNumber(feePrices.writeFactor)))])),
            ("parameters", .string("0x" + Bytes.hex(parameters))),
        ])
    }
}
