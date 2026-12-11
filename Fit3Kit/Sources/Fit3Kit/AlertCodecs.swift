// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// Notification agent (service 7) and call agent (service 3).
// Notification packets: ported from Fit3NotificationCodec.kt in yuriyurin/Fit3-App (GPL-3.0-only).
// Call packets: as documented and verified on a real band by GokulArumugam/Fit3Bridge
// (GPL-3.0), recovered from Samsung's SACallHandlerService.
import Foundation

// MARK: - Notifications (service 7)

public enum NotificationCodec {
    /// Capability request; the band answers with message id 13 (icon format / sizes).
    public static let iconCapabilityRequest: [UInt8] = [0x0d]

    /// New notification. Message 0 shows a pop-up, message 5 is silent.
    /// Title/app name are cut to 60 UTF-8 bytes and the body to 100 bytes, as the official plugin does.
    ///
    /// An app icon is announced with `iconUrl` ("APP_ICON_<appId>"); the band then asks for the
    /// image with message 3 (see `NotificationIconCodec`). `iconNewlyAdded` tells the band the
    /// icon changed or was not sent yet in this connection. A band with the 1-bit icon format
    /// takes the icon inline instead (`iconBinary`).
    public static func newNotification(sequence: Int32, title: String, text: String, appName: String,
                                       packageName: String, when date: Date, appId: Int,
                                       popup: Bool = true, category: String? = nil,
                                       iconUrl: String? = nil, iconBinary: [UInt8]? = nil,
                                       iconNewlyAdded: Bool = false) -> [UInt8] {
        precondition(sequence > 0)
        func shortText(_ id: UInt8, _ value: String) -> [UInt8] {
            let bytes = utf8Prefix(value, maxBytes: 60)
            return [id, UInt8(bytes.count)] + bytes
        }
        let body = utf8Prefix(text, maxBytes: 100)
        let hasCategory = !(category ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let millis = Int64((date.timeIntervalSince1970 * 1000).rounded(.down))

        let iconBinary = iconBinary.flatMap { $0.count <= 0xffff ? $0 : nil }
        let extras = (hasCategory ? 1 : 0) + (iconBinary != nil ? 1 : 0) + (iconUrl != nil ? 1 : 0)
            + (iconUrl != nil && iconNewlyAdded ? 1 : 0)
        var out: [UInt8] = [0x80 | (popup ? 0 : 5), UInt8(10 + extras)]
        out += [0, 1]                               // normal notification
        out += [1] + LE.i32(sequence)
        out += shortText(6, String(appId))
        out += [2] + LE.i64(millis)
        out += shortText(3, title)
        out += [4] + LE.u16(body.count) + body      // body uses a 2-byte length
        out += shortText(14, appName)
        out += [15, 1]
        out += [16, 0]
        if hasCategory, let category { out += shortText(12, category) }
        if let iconBinary { out += [7] + LE.u32(UInt32(iconBinary.count)) + iconBinary }
        if let iconUrl { out += shortText(9, iconUrl) }
        if iconUrl != nil && iconNewlyAdded { out += [19, 1] }
        out += shortText(18, packageName)
        return out
    }

    /// Removes a notification the phone sent earlier: fixed message 1, parameter 1 = sequence.
    public static func deleteFromMobile(sequence: Int32) -> [UInt8] {
        [0x01] + SAParam.int(1, sequence)
    }

    public static let clearAllFromMobile: [UInt8] = [0x08]

    /// What the band did with notifications on its side.
    public enum BandCommand: Equatable {
        /// Message 2: one notification deleted on the band (the sequence it was sent with).
        case deleted(sequence: Int32)
        /// Message 9: every notification cleared on the band.
        case clearedAll
    }

    /// Parses band requests 2 and 9 (as in Fit3-App's `parseBandCommand`): the sequence is the
    /// first int parameter with id 1 and a positive value.
    public static func parseBandCommand(_ message: [UInt8]) -> BandCommand? {
        guard let h = SAHeader(message), h.type == SAHeader.request else { return nil }
        switch h.id {
        case 2:
            // A variable-format message has a parameter count after the header.
            let first = h.format == SAHeader.variable ? 2 : 1
            var i = first
            while i + 5 <= message.count {
                if message[i] == 1, let value = LE.readI32(message, i + 1), value > 0 { return .deleted(sequence: value) }
                i += 1
            }
            return nil
        case 9:
            return .clearedAll
        default:
            return nil
        }
    }

    public static func isIconCapability(_ message: [UInt8]) -> Bool {
        guard let h = SAHeader(message) else { return false }
        return h.id == 13 && message.count >= 2
    }

    /// Band acknowledgement: `40 01 <sequence LE32> 0b <1 = accepted>`.
    public static func parseAck(_ message: [UInt8]) -> (sequence: Int32, accepted: Bool)? {
        guard message.count == 8, message[0] == 0x40, message[1] == 1, message[6] == 11,
              let sequence = LE.readI32(message, 2) else { return nil }
        return (sequence, message[7] == 1)
    }
}

// MARK: - Calls (service 3)

public enum CallCodec {
    public enum State: UInt8 { case idle = 0, ringing = 1, offhook = 2 }

    /// Requests the band sends to the phone on service 3.
    public enum BandAction: Equatable {
        case silence, showOnPhone, reject, missedSync, callBack, rejectWithMessage, clearMissed, unknown(Int)
    }

    static let agentName = "com.samsung.android.providers.sacall.SACallHandlerService"

    static func text(_ id: UInt8, _ value: String) -> [UInt8] {
        let bytes = utf8Prefix(value, maxBytes: 127)
        return [id, UInt8(bytes.count)] + bytes
    }

    /// Sent on connect and again before each ringing call.
    public static func enableNotification(_ on: Bool = true) -> [UInt8] { [0x08, on ? 1 : 0] }

    public static func state(_ s: State) -> [UInt8] { [0x03, s.rawValue] }

    public static let missedCallDeleteFromMobile: [UInt8] = [0x07]

    /// Contact info for an incoming call (message 2, variable, 7 parameters).
    public static func contactPacket(name: String, number: String, when date: Date = Date(),
                                     video: Bool = false, dndException: Bool = false) -> [UInt8] {
        let shownName = name == number ? "" : name
        var out: [UInt8] = [0x82, 7]
        out += [0, video ? 0 : 1]                    // call type: 1 = voice
        out += [7] + LE.u32(1)                       // sequence id
        out += text(5, agentName)
        out += [6] + LE.i64(Int64((date.timeIntervalSince1970 * 1000).rounded()))
        out += text(4, shownName)
        out += text(3, number)
        out += [9, dndException ? 1 : 0]
        return out
    }

    /// Missed call (message 6 with alert, 10 = silent update).
    public static func missedCallPacket(name: String, number: String, when date: Date = Date(),
                                        alert: Bool = true) -> [UInt8] {
        let shownName = name == number ? "" : name
        var out: [UInt8] = [0x80 | (alert ? 6 : 10), 3]
        out += text(4, shownName)
        out += text(3, number)
        out += [6] + LE.i64(Int64((date.timeIntervalSince1970 * 1000).rounded()))
        return out
    }

    public static func parseBandAction(_ m: [UInt8]) -> BandAction? {
        guard let first = m.first, first & 0x40 == 0 else { return nil }
        switch Int(first & 0x3f) {
        case 1: return .silence
        case 4: return .showOnPhone
        case 5: return .reject
        case 9: return .missedSync
        case 13: return .callBack
        case 14: return .rejectWithMessage
        case 15: return .clearMissed
        case let id: return .unknown(id)
        }
    }
}
