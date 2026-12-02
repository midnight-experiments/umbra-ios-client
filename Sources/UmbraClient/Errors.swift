// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The errors the client library throws, one type for each kind the TypeScript throws: a value out of range, a failure
// of the server or of a seam, a manifest refused, and the call errors of a route.

/// A value a function does not take: the TypeScript's `RangeError`.
public struct RangeError: Error, CustomStringConvertible, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// A failure that no value given explains (the TypeScript's plain `Error`): a server, a seam or the hash gave something
/// the format never holds.
public struct Failure: Error, CustomStringConvertible, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// The largest integer a JavaScript number holds exactly: 2^53 − 1. The TypeScript refuses counts and positions past
/// it, and so does this port, so both refuse the same manifests and files.
public let maxSafeInteger = 9_007_199_254_740_991

/// Throws a `RangeError` unless `value` is at least `min` and at most 2^53 − 1 (the TypeScript's `checkCount`).
public func checkCount(_ value: Int, _ what: String, min: Int = 0) throws {
    if value < min || value > maxSafeInteger { throw RangeError("\(what) must be an integer of at least \(min), got \(value)") }
}
