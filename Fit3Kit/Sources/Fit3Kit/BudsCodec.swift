// SPDX-License-Identifier: GPL-3.0-only
//
// Galaxy Buds settings over Bluetooth LE.
//
// The message IDs and payloads come from GalaxyBudsClient (GPL-3.0,
// https://github.com/timschneeb/GalaxyBudsClient). The Bluetooth LE data channel, the frame
// encoder and the Battery Service roles follow Pinna (https://github.com/ZASAonSK/Pinna), which
// is under the MIT License:
//
//   Copyright (c) 2026 ZASAonSK
//
//   Permission is hereby granted, free of charge, to any person obtaining a copy of this software
//   and associated documentation files (the "Software"), to deal in the Software without
//   restriction, including without limitation the rights to use, copy, modify, merge, publish,
//   distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
//   Software is furnished to do so, subject to the following conditions:
//
//   The above copyright notice and this permission notice shall be included in all copies or
//   substantial portions of the Software.
//
//   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING
//   BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
//   NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
//   DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
//
// Over Bluetooth LE the earbuds carry out settings written to the data channel but never report
// their current state (that only goes over Bluetooth Classic, which iOS keeps closed to apps).

import Foundation

/// One Galaxy Buds message: `FD | size (2 bytes LE) | id | payload | CRC16 (LE) | DD`.
/// `size & 0x3FF` = 1 (id) + payload + 2 (CRC); bit 0x1000 marks a response, 0x2000 a fragment.
/// The CRC is CRC-16/XMODEM (polynomial 0x1021, start 0) over `id + payload`.
public enum BudsFrame {
    public static let start: UInt8 = 0xFD
    public static let end: UInt8 = 0xDD

    public static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return crc
    }

    public static func encode(id: UInt8, payload: [UInt8] = []) -> [UInt8] {
        let body = [id] + payload
        let crc = crc16(body)
        let size = body.count + 2
        return [start, UInt8(size & 0xFF), UInt8((size >> 8) & 0x03)] + body
            + [UInt8(crc & 0xFF), UInt8(crc >> 8), end]
    }

    /// One whole frame, or nil when a marker, the size or the CRC is wrong.
    public static func decode(_ bytes: [UInt8]) -> (id: UInt8, payload: [UInt8], isResponse: Bool)? {
        guard bytes.count >= 6, bytes[0] == start, bytes[bytes.count - 1] == end, bytes[2] & 0x20 == 0 else { return nil }
        let size = (Int(bytes[1]) | Int(bytes[2]) << 8) & 0x3FF
        guard size >= 3, bytes.count == size + 4 else { return nil }
        let payload = Array(bytes[4..<(1 + size)])
        let crc = UInt16(bytes[1 + size]) | UInt16(bytes[2 + size]) << 8
        guard crc16([bytes[3]] + payload) == crc else { return nil }
        return (bytes[3], payload, bytes[2] & 0x10 != 0)
    }
}

public enum BudsNoiseMode: UInt8, CaseIterable, Codable, Sendable {
    case off = 0, anc = 1, ambient = 2, adaptive = 3
}

/// A settings message for the earbuds.
public struct BudsCommand: Equatable, Sendable {
    public let id: UInt8
    public let payload: [UInt8]

    public init(id: UInt8, payload: [UInt8] = []) {
        self.id = id
        self.payload = payload
    }

    public var frame: [UInt8] { BudsFrame.encode(id: id, payload: payload) }

    /// Equalizer presets 0…5 (normal, bass boost, soft, dynamic, clear, treble boost); 6 is custom.
    public static let customPreset = 6
    public static let presetCount = 6
    /// Custom equalizer bands, lowest first: 63 Hz … 16 kHz.
    public static let bandCount = 9
    public static let bandRange = -10...10
    /// Galaxy Buds4 Pro: ambient sound volume 0…4 (GalaxyBudsClient).
    public static let ambientLevels = 5
    /// Left/right balance 0…32, 16 is the centre.
    public static let balanceRange = 0...32

    private static func flag(_ on: Bool) -> UInt8 { on ? 1 : 0 }
    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> UInt8 {
        UInt8(min(range.upperBound, max(range.lowerBound, value)))
    }

    public static func noiseMode(_ mode: BudsNoiseMode) -> BudsCommand { .init(id: 0x78, payload: [mode.rawValue]) }
    public static func ambientLevel(_ level: Int) -> BudsCommand {
        .init(id: 0x84, payload: [clamp(level, 0...(ambientLevels - 1))])
    }
    public static func voiceDetect(_ on: Bool) -> BudsCommand { .init(id: 0x7A, payload: [flag(on)]) }
    public static func equalizer(preset: Int) -> BudsCommand { .init(id: 0x86, payload: [clamp(preset, 0...customPreset)]) }
    /// `[9, band1 … band9]`, each −10…+10 as a signed byte. Send `equalizer(preset: 6)` after it.
    public static func customEqualizer(_ bands: [Int]) -> BudsCommand {
        let values = (0..<bandCount).map { i -> UInt8 in
            let v = i < bands.count ? min(bandRange.upperBound, max(bandRange.lowerBound, bands[i])) : 0
            return UInt8(bitPattern: Int8(v))
        }
        return .init(id: 0x89, payload: [UInt8(bandCount)] + values)
    }
    public static func balance(_ value: Int) -> BudsCommand { .init(id: 0x8F, payload: [clamp(value, balanceRange)]) }
    /// Hear your own voice (ambient sound) during calls.
    public static func sidetone(_ on: Bool) -> BudsCommand { .init(id: 0x8B, payload: [flag(on)]) }
    public static func gameMode(_ on: Bool) -> BudsCommand { .init(id: 0x85, payload: [flag(on)]) }
    public static func noiseControlWithOneEarbud(_ on: Bool) -> BudsCommand { .init(id: 0x6F, payload: [flag(on)]) }
    public static func pauseWhenRemoved(_ on: Bool) -> BudsCommand { .init(id: 0x6C, payload: [flag(on)]) }
    /// The earbuds store "switching disabled", hence the inversion.
    public static func seamlessSwitching(_ on: Bool) -> BudsCommand { .init(id: 0xAF, payload: [flag(!on)]) }
    public static func findEarbuds(_ start: Bool) -> BudsCommand { .init(id: start ? 0xA0 : 0xA1) }
}

/// Standard Bluetooth LE services the earbuds expose next to the data channel.
public enum BudsGATT {
    public static let dataChannelService = "A7A473E9-19C6-491B-AEA6-7EA92B8F043A"
    /// Phone → earbuds.
    public static let dataChannelWrite = "A7A48311-19C6-491B-AEA6-7EA92B8F043A"
    public static let batteryService = "180F"
    public static let batteryLevel = "2A19"
    public static let presentationFormat = "2904"
    public static let deviceInformation = "180A"
    public static let modelNumber = "2A24"
    public static let firmwareRevision = "2A26"
    public static let volumeControlService = "1844"
    public static let volumeState = "2B7D"
    public static let volumeControlPoint = "2B7E"

    public enum Part: String, Codable, Sendable { case left, right, chargingCase }

    /// Which battery a Battery Service instance reports, from the description field of its
    /// `2904` presentation format (bytes 5–6, little-endian): 0x010D left, 0x010E right, 0x0110 case.
    public static func batteryPart(presentationFormat bytes: [UInt8]) -> Part? {
        guard bytes.count >= 7 else { return nil }
        switch Int(bytes[5]) | Int(bytes[6]) << 8 {
        case 0x010D: return .left
        case 0x010E: return .right
        case 0x0110: return .chargingCase
        default: return nil
        }
    }

    /// A battery level 0…100; anything else means "not available".
    public static func batteryPercent(_ bytes: [UInt8]) -> Int? {
        guard let v = bytes.first, v <= 100 else { return nil }
        return Int(v)
    }

    /// Volume state `[volume 0…255, mute, change counter]`.
    public static func volumeState(_ bytes: [UInt8]) -> (volume: Int, muted: Bool, counter: UInt8)? {
        guard bytes.count >= 3 else { return nil }
        return (Int(bytes[0]), bytes[1] != 0, bytes[2])
    }

    /// Volume control point: set the volume (opcode 4) with the last change counter.
    public static func setVolume(_ volume: Int, counter: UInt8) -> [UInt8] {
        [0x04, counter, UInt8(min(255, max(0, volume)))]
    }
}

/// What Galaxy Buds broadcast to everyone nearby (Samsung manufacturer data, company ID 0x0075),
/// whether or not a phone has a Bluetooth LE link with them. Layout from Pinna, measured on
/// Buds3 Pro and seen in the same form from a Buds4 Pro: iOS joins the advertisement (26 bytes) and
/// the scan response (13 bytes) into one 39-byte value. The model and colour ID is big-endian at
/// offset 14; the scan response is `[status] [6-byte identity] [case] [left] [right] [3 bytes]`.
/// A battery value above 100 means "not available".
public struct BudsBroadcast: Equatable, Sendable {
    public let modelColorID: Int
    /// The same for both earbuds of one pair; nil when the scan response is missing.
    public let identity: [UInt8]?
    public let left: Int?
    public let right: Int?
    public let chargingCase: Int?

    public static let header: [UInt8] = [0x75, 0x00, 0x42, 0x09, 0x81, 0x02, 0x14, 0x15]
    public static let fullLength = 39
    public static let scanResponseOffset = 26

    public var hasBattery: Bool { left != nil || right != nil || chargingCase != nil }

    /// Galaxy Buds4 Pro colour IDs (Pinna's model table: 359, 360, 361).
    public var modelName: String? {
        (359...361).contains(modelColorID) ? "Galaxy Buds4 Pro" : nil
    }

    public static func decode(_ bytes: [UInt8]) -> BudsBroadcast? {
        guard bytes.count >= 16, bytes.starts(with: header) else { return nil }
        let model = Int(bytes[14]) << 8 | Int(bytes[15])
        guard bytes.count == fullLength else {
            return BudsBroadcast(modelColorID: model, identity: nil, left: nil, right: nil, chargingCase: nil)
        }
        let r = scanResponseOffset
        func percent(_ v: UInt8) -> Int? { v <= 100 ? Int(v) : nil }
        return BudsBroadcast(modelColorID: model, identity: Array(bytes[(r + 1)...(r + 6)]),
                             left: percent(bytes[r + 8]), right: percent(bytes[r + 9]),
                             chargingCase: percent(bytes[r + 7]))
    }
}
