// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// Small byte helpers shared by the codecs.
import Foundation

public struct Fit3Error: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

@inline(__always)
func ensure(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw Fit3Error(message()) }
}

enum LE {
    static func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }

    static func u32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)]
    }

    static func i32(_ v: Int32) -> [UInt8] { u32(UInt32(bitPattern: v)) }

    static func i64(_ v: Int64) -> [UInt8] {
        let u = UInt64(bitPattern: v)
        return (0..<8).map { UInt8((u >> (8 * UInt64($0))) & 0xff) }
    }

    /// Reads an unsigned little-endian 16-bit value, or nil if out of range.
    static func readU16(_ b: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 2 <= b.count else { return nil }
        return Int(b[offset]) | (Int(b[offset + 1]) << 8)
    }

    /// Reads a little-endian 32-bit value as UInt32, or nil if out of range.
    static func readU32(_ b: [UInt8], _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= b.count else { return nil }
        return UInt32(b[offset]) | (UInt32(b[offset + 1]) << 8) |
            (UInt32(b[offset + 2]) << 16) | (UInt32(b[offset + 3]) << 24)
    }

    static func readI32(_ b: [UInt8], _ offset: Int) -> Int32? {
        readU32(b, offset).map { Int32(bitPattern: $0) }
    }
}

public extension Array where Element == UInt8 {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        let clean = hex.filter { !$0.isWhitespace }
        guard clean.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        self = out
    }
}

/// Truncates a string to at most `maxBytes` UTF-8 bytes without splitting a character.
func utf8Prefix(_ value: String, maxBytes: Int) -> [UInt8] {
    var out: [UInt8] = []
    for character in value {
        let encoded = Array(String(character).utf8)
        if out.count + encoded.count > maxBytes { break }
        out += encoded
    }
    return out
}
