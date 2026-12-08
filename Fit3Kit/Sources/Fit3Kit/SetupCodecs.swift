// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// Samsung SAMessageData header plus the OOBE (service 1) and Settings (service 11) messages.
// Ported from SaMessageCodec.kt, Fit3OobeCodec.kt, Fit3BatteryCodec.kt and Fit3Languages.kt
// in yuriyurin/Fit3-App (GPL-3.0-only).
import Foundation

/// First byte of every SAP message: `format<<7 | type<<6 | id`.
/// format 0 = fixed, 1 = variable (next byte is a parameter count); type 0 = request, 1 = response.
public struct SAHeader: Equatable {
    public let format: Int
    public let type: Int
    public let id: Int

    public static let fixed = 0, variable = 1
    public static let request = 0, response = 1

    public init?(_ message: [UInt8]) {
        guard let value = message.first else { return nil }
        format = Int(value >> 7) & 1
        type = Int(value >> 6) & 1
        id = Int(value & 0x3f)
    }

    public static func byte(format: Int, type: Int, id: Int) -> UInt8 {
        precondition((0...1).contains(format) && (0...1).contains(type) && (0...63).contains(id))
        return UInt8((format << 7) | (type << 6) | id)
    }
}

/// Parameter encoders: one id byte followed by the value (little-endian numbers).
enum SAParam {
    static func byte(_ id: Int, _ value: Int) -> [UInt8] { [UInt8(id), UInt8(value)] }
    static func short(_ id: Int, _ value: Int) -> [UInt8] { [UInt8(id)] + LE.u16(value) }
    static func int(_ id: Int, _ value: Int32) -> [UInt8] { [UInt8(id)] + LE.i32(value) }
    static func long(_ id: Int, _ value: Int64) -> [UInt8] { [UInt8(id)] + LE.i64(value) }
    /// id, 1-byte length, UTF-8 bytes (at most 255).
    static func string(_ id: Int, _ value: String, maxBytes: Int = 255) -> [UInt8] {
        let raw = utf8Prefix(value, maxBytes: min(maxBytes, 255))
        return [UInt8(id), UInt8(raw.count)] + raw
    }
}

// MARK: - OOBE (service 1), run on every connect: WatchInfo -> DeviceStatus -> InitSettings -> Agreement

public enum OobeCodec {
    public static let deviceStatusRequest: [UInt8] = [0x02, 0x01, 0x00]
    public static let userAgreementRequest: [UInt8] = [0x84, 0x01, 0x01]

    /// Step 3. Also used on its own as "sync time".
    /// `83 01 <locale LE16> 02 00 03 <len> <epoch seconds ASCII> 04 <negative?> <|offset| LE16> 05 <24h?>`
    public static func initSettingsRequest(date: Date, timeZone: TimeZone, localeId: Int, hour24: Bool) -> [UInt8] {
        precondition((0...0xffff).contains(localeId))
        let offset = timeZone.secondsFromGMT(for: date)
        let absOffset = min(abs(offset), 0xffff)
        let epoch = Array(String(Int64(date.timeIntervalSince1970.rounded(.down))).utf8)
        var out: [UInt8] = [0x83]
        out += [1] + LE.u16(localeId)
        out += [2, 0]                          // roaming off
        out += [3, UInt8(epoch.count)] + epoch
        out += [4, offset < 0 ? 1 : 0] + LE.u16(absOffset)
        out += [5, hour24 ? 1 : 0]
        return out
    }

    /// Returns 1…4 for the OOBE responses 0x41…0x44, otherwise nil.
    public static func responseId(_ message: [UInt8]) -> Int? {
        guard let header = message.first, (0x41...0x44).contains(header) else { return nil }
        return Int(header & 0x3f)
    }
}

// MARK: - Settings (service 11)

public enum BatteryCodec {
    public struct Reading: Equatable {
        public let percent: Int
        public let charging: Bool
    }

    public static let request: [UInt8] = [0x02]

    /// Reply `0x42` with parameters 5 = level (0-100) and 6 = charging mode (0-3), any order.
    public static func parse(_ message: [UInt8]) -> Reading? {
        guard let h = SAHeader(message), h.type == SAHeader.response, h.id == 2 else { return nil }
        var level: Int?
        var charging: Int?
        var i = 1
        while i + 1 < message.count {
            let id = message[i], value = Int(message[i + 1])
            if id == 5, value <= 100 { level = value }
            if id == 6, value <= 3 { charging = value }
            i += 2
        }
        if level == nil || charging == nil {
            // Resync fallback for replies containing an extra field of a different width.
            var p = 1
            while p < message.count - 1 {
                let value = Int(message[p + 1])
                if message[p] == 5, value <= 100 { level = value }
                if message[p] == 6, value <= 3 { charging = value }
                p += 1
            }
        }
        guard let level, let charging else { return nil }
        return Reading(percent: level, charging: charging != 0)
    }
}

public enum SettingsCodec {
    /// Band UI language: service 11, message 1, parameter 4 = locale id (LE16).
    public static func languagePacket(localeId: Int) -> [UInt8] {
        [SAHeader.byte(format: 0, type: 0, id: 1)] + SAParam.short(4, localeId)
    }
}

/// Locale ids from Samsung's LocaleUtils for the languages present in the R390 firmware.
public enum BandLanguages {
    public static let ids: [String: Int] = [
        "ar": 0, "az-AZ": 2, "be-BY": 92, "bg": 4, "bn-BD": 79, "bn-IN": 93, "bs": 7, "ca": 8,
        "cs": 9, "da": 10, "de": 11, "el": 12, "en": 13, "en-CA": 77, "en-PH": 78, "en-US": 100,
        "es-ES": 14, "es-US": 83, "et-EE": 101, "eu-ES": 91, "fa": 17, "fi": 18, "fr": 20, "fr-CA": 84,
        "ga": 21, "gl-ES": 104, "hi": 24, "hr": 25, "hu": 26, "hy-AM": 90, "id": 28, "is-IS": 29,
        "it": 30, "he": 31, "ja": 32, "ka-GE": 105, "kk-KZ": 34, "ko": 37, "ky-KG": 38, "lt": 40,
        "lv": 41, "mk-MK": 43, "mn-MN": 45, "mr-IN": 46, "ms-MY": 47, "nb": 49, "nl": 51, "pl": 54,
        "pt-BR": 82, "pt-PT": 55, "ro": 56, "ru": 57, "sk": 59, "sl": 60, "sq-AL": 61, "sr": 62,
        "sv": 63, "tg": 87, "th": 68, "tk": 88, "fil": 19, "tr": 69, "uk": 71, "ur-PK": 72,
        "uz-UZ": 89, "vi": 73, "zh-CN": 96, "zh-HK": 80, "zh-TW": 81,
    ]

    /// Maps an iOS language tag such as "zh-Hant-TW", "zh-Hans-CN", "en-US" or "pt-BR" to a band
    /// locale id. Falls back to English (13).
    public static func localeId(forLanguageTag tag: String) -> Int {
        let parts = tag.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        guard let language = parts.first?.lowercased() else { return 13 }
        let script = parts.dropFirst().first { $0.count == 4 }?.capitalized
        let region = parts.dropFirst().first { $0.count == 2 || $0.count == 3 && Int($0) != nil }?.uppercased()

        if language == "zh" {
            if script == "Hant" || (script == nil && ["TW", "HK", "MO"].contains(region ?? "")) {
                return region == "HK" || region == "MO" ? ids["zh-HK"]! : ids["zh-TW"]!
            }
            return ids["zh-CN"]!
        }
        let normalized: String
        switch language {
        case "iw": normalized = "he"
        case "in": normalized = "id"
        case "tl": normalized = "fil"
        case "no", "nn": normalized = "nb"
        default: normalized = language
        }
        if let region, let id = ids["\(normalized)-\(region)"] { return id }
        if let id = ids[normalized] { return id }
        // Languages only listed with a region (e.g. "es-ES", "pt-PT"): take the first match.
        if let match = ids.keys.sorted().first(where: { $0.hasPrefix(normalized + "-") }) { return ids[match]! }
        return 13
    }
}
