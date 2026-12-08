// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// App icons for notifications (service 7).
// Ported from Fit3NotificationCodec.kt, Fit3NotificationIconSender.kt and Fit3BleClient.kt in
// yuriyurin/Fit3-App (GPL-3.0-only), which follow Samsung's notification plugin.
//
// Flow: the phone asks for the icon capability (message 13); the band answers with an image format
// and the square sizes it accepts (Fit3: format 3, sizes 52 and 112). A notification names its icon
// as "APP_ICON_<appId>"; the band asks for that image with message 3 and a size, and the phone
// answers with message 3 (response). An answer over 980 bytes goes as numbered chunks (message 63)
// that the band acknowledges as a whole with message 62.
import Foundation

public enum NotificationIconCodec {
    public struct Capability: Equatable {
        public let format: Int
        public let sizes: [Int]
    }

    /// Message 3 (request from the band, response from the phone).
    static let iconMessage = 3
    /// Answers up to this size go in one message; larger ones are chunked.
    public static let directLimit = 980

    /// Capability (message 13): a parameter count, then id/value byte pairs; id 5 is the image
    /// format and id 6 a length-prefixed list of square sizes.
    public static func parseCapability(_ message: [UInt8]) -> Capability? {
        guard let h = SAHeader(message), h.id == 13, message.count >= 2 else { return nil }
        var i = 2
        var format = 0
        var sizes: [Int] = []
        for _ in 0..<Int(message[1]) {
            guard i + 1 < message.count else { break }
            let id = message[i], value = Int(message[i + 1])
            i += 2
            switch id {
            case 5:
                format = value
            case 6:
                let end = min(i + value, message.count)
                sizes = message[i..<end].map(Int.init)
                i = end
            default:
                break
            }
        }
        return Capability(format: format, sizes: sizes)
    }

    /// The band's icon request: message 3, parameter 9 = the icon's URL, parameter 35 = size.
    public static func parseRequest(_ message: [UInt8]) -> (url: String, size: Int)? {
        guard let h = SAHeader(message), h.id == iconMessage, h.type == SAHeader.request else { return nil }
        var i = 1
        var url: String?
        var size = 35
        for _ in 0..<2 {
            guard i < message.count else { break }
            let id = message[i]
            i += 1
            switch id {
            case 9:
                guard i < message.count else { break }
                let length = Int(message[i])
                i += 1
                if i + length <= message.count {
                    url = String(decoding: message[i..<(i + length)], as: UTF8.self)
                    i += length
                }
            case 35:
                if i < message.count {
                    size = Int(message[i])
                    i += 1
                }
            default:
                break
            }
        }
        guard let url, url.hasPrefix("APP_ICON_"), (16...112).contains(size) else { return nil }
        return (url, size)
    }

    /// The answer to an icon request: URL, the image in the band's format, and the size.
    public static func response(url: String, image: [UInt8], size: Int) -> [UInt8] {
        precondition(image.count <= 0xffff)
        let urlBytes = utf8Prefix(url, maxBytes: 60)
        var out: [UInt8] = [SAHeader.byte(format: SAHeader.fixed, type: SAHeader.response, id: iconMessage)]
        out += [9, UInt8(urlBytes.count)] + urlBytes
        out += [7] + LE.u32(UInt32(image.count)) + image
        out += SAParam.int(35, Int32(size))
        return out
    }

    /// Converts a `size`×`size` image (RGBA, 8 bits each, not premultiplied, row by row) to the
    /// band's format: 1 = 1 bit a pixel (opaque = set, most significant bit first), 2 = RGB565
    /// little-endian, 3 = R G B (255 − alpha), 5 = transparency byte + RGB565 big-endian.
    public static func encode(rgba: [UInt8], size: Int, format: Int) -> [UInt8]? {
        guard size > 0, rgba.count == size * size * 4, [1, 2, 3, 5].contains(format) else { return nil }
        if format == 1 {
            let rowBytes = (size + 7) / 8
            var bits = [UInt8](repeating: 0, count: size * rowBytes)
            for y in 0..<size {
                for x in 0..<size where rgba[(y * size + x) * 4 + 3] > 128 {
                    bits[y * rowBytes + x / 8] |= UInt8(1 << (7 - x % 8))
                }
            }
            return bits
        }
        var out: [UInt8] = []
        out.reserveCapacity(size * size * (format == 3 ? 4 : format == 5 ? 3 : 2))
        for p in 0..<(size * size) {
            let r = rgba[p * 4], g = rgba[p * 4 + 1], b = rgba[p * 4 + 2], a = rgba[p * 4 + 3]
            switch format {
            case 2:
                let rgb565 = (UInt16(r & 0xf8) << 8) | (UInt16(g & 0xfc) << 3) | UInt16(b >> 3)
                out += [UInt8(rgb565 & 0xff), UInt8(rgb565 >> 8)]
            case 3:
                out += [r, g, b, 255 - a]
            default:
                out += [a > 127 ? 0 : 0xff, (r & 0xf8) | (g >> 5), ((g << 3) & 0xe0) | (b >> 3)]
            }
        }
        return out
    }
}

/// Sends large icon answers as chunks and tracks the band's acknowledgement.
///
/// Chunk: `3F <version << 3 | 0 first, 1 middle, 2 last> <chunk number LE32> <data>`.
/// Acknowledgement: `3E <version << 3 | result> …` (6 bytes); a non-zero result means accepted.
/// A failed or unanswered transfer is tried three times in all. One transfer at a time.
public final class NotificationIconSender {
    public struct Batch: Equatable {
        public let version: Int
        public let packets: [[UInt8]]
    }

    public struct Update: Equatable {
        public var batch: Batch?
        public var acceptedKey: String?
        public var failedKey: String?
    }

    private struct Job {
        let key: String
        let payload: [UInt8]
        var attempt = 0
    }

    private let maxPacket: Int
    private var pending: [Job] = []
    private var current: Job?
    private var version = 0

    public init(maxPacket: Int = 980) {
        precondition((64...980).contains(maxPacket))
        self.maxPacket = maxPacket
    }

    public func reset() {
        pending.removeAll()
        current = nil
    }

    public func isCurrent(_ expectedVersion: Int) -> Bool { current != nil && version == expectedVersion }

    public func enqueue(key: String, payload: [UInt8]) -> Update {
        guard payload.count > maxPacket, payload.count <= 65_536 else { return Update(failedKey: key) }
        if current?.key == key || pending.contains(where: { $0.key == key }) { return Update() }
        if pending.count >= 32 { return Update(failedKey: key) }
        pending.append(Job(key: key, payload: payload))
        return current == nil ? startNext() : Update()
    }

    public func acknowledge(_ message: [UInt8]) -> Update {
        guard message.count == 6, message[0] == 62, current != nil else { return Update() }
        let flag = Int(message[1])
        guard flag >> 3 == version else { return Update() }
        return finish(accepted: flag & 3 != 0)
    }

    public func timeout(_ expectedVersion: Int) -> Update {
        isCurrent(expectedVersion) ? finish(accepted: false) : Update()
    }

    private func finish(accepted: Bool) -> Update {
        guard let job = current else { return Update() }
        current = nil
        if !accepted && job.attempt < 2 {
            var retry = job
            retry.attempt += 1
            pending.insert(retry, at: 0)
        }
        var next = startNext()
        if accepted { next.acceptedKey = job.key }
        if !accepted && job.attempt >= 2 { next.failedKey = job.key }
        return next
    }

    private func startNext() -> Update {
        guard !pending.isEmpty else { return Update() }
        let job = pending.removeFirst()
        current = job
        version = (version + 1) % 32
        let capacity = maxPacket - 6
        var packets: [[UInt8]] = []
        var offset = 0
        var number: UInt32 = 0
        while offset < job.payload.count {
            let count = min(capacity, job.payload.count - offset)
            let flag = number == 0 ? 0 : (offset + count == job.payload.count ? 2 : 1)
            packets.append([63, UInt8((version << 3) | flag)] + LE.u32(number)
                           + job.payload[offset..<(offset + count)])
            offset += count
            number += 1
        }
        return Update(batch: Batch(version: version, packets: packets))
    }
}
