// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// Watch faces (SAP service 6). Ported from Fit3SapCodec.kt in yuriyurin/Fit3-App (GPL-3.0-only),
// with the Swift layout of WatchFaceCodec.swift in GokulArumugam/Fit3Bridge.
//
// Only faces that are already installed on the band can be listed and selected over BLE.
// Installing a new face needs Bluetooth Classic (RFCOMM), which iOS apps cannot use.
//
//   all faces info  req 00 → [hdr 0] 00 <curWireId> 01 <max> 02 <count> 03 <count> <entries…>
//   installed list  req 01 → [hdr 1] 03 <count> <entries…>
//   current face    req 02 → [hdr 2] 04 <id> 1d <style>
//   select face     03 04 <id> 1d <style> → [hdr 3] 04 <id> 1d <style>
//
// Entry: 18 <fieldCount>, then <field> <value> pairs. Fields 5/6/7/17/19 carry <length> bytes
// (6 = name, often "wf_name-NNNNN"). An unknown field rejects the whole list (fail closed).
import Foundation

public enum WatchFaceCodec {
    public static let allFacesInfoRequest: [UInt8] = [0x00]
    public static let installedFacesRequest: [UInt8] = [0x01]
    public static let currentFaceRequest: [UInt8] = [0x02]

    public struct Face: Equatable, Identifiable {
        /// Full id; may be above 255 when the name is "wf_name-NNNNN".
        public let faceId: Int
        public let sampler: Int
        public let name: String?
        public let current: Bool

        public var id: String { "\(faceId)-\(sampler)" }
        /// The low byte the band uses in its messages.
        public var wireId: Int { faceId & 0xff }
        /// Like Fit3-App: a face whose full id does not fit in one byte is never selected
        /// remotely, so a low-byte alias can never pick a different face.
        public var selectable: Bool { (1...255).contains(faceId) }
    }

    public struct FacesInfo: Equatable {
        public let currentId: Int
        public let maximum: Int
        public let faces: [Face]
    }

    public struct Selection: Equatable {
        public let wireId: Int
        public let sampler: Int
    }

    public static func setCurrentFaceRequest(_ face: Face) -> [UInt8]? {
        guard face.selectable, (0...9).contains(face.sampler) else { return nil }
        return [0x03, 0x04, UInt8(face.faceId), 0x1d, UInt8(face.sampler)]
    }

    // MARK: Parsing

    private static func isResponse(_ m: [UInt8], id: Int) -> Bool {
        guard let h = SAHeader(m) else { return false }
        return h.type == SAHeader.response && h.id == id
    }

    /// Response to `allFacesInfoRequest`.
    public static func parseAllFacesInfo(_ m: [UInt8]) -> FacesInfo? {
        guard isResponse(m, id: 0), m.count >= 9, m[1] == 0, m[3] == 1, m[5] == 2, m[7] == 3, m[6] == m[8]
        else { return nil }
        let maximum = Int(m[4]), count = Int(m[8])
        guard maximum > 0, count <= maximum, let faces = parseEntries(m, start: 9, count: count) else { return nil }
        if !faces.isEmpty {
            let current = faces.filter(\.current)
            guard current.count == 1, current[0].wireId == Int(m[2]) else { return nil }
        }
        return FacesInfo(currentId: faces.first(where: \.current)?.faceId ?? Int(m[2]), maximum: maximum, faces: faces)
    }

    /// Response to `installedFacesRequest`.
    public static func parseInstalledFaces(_ m: [UInt8]) -> [Face]? {
        guard isResponse(m, id: 1), m.count >= 3, m[1] == 3 else { return nil }
        return parseEntries(m, start: 3, count: Int(m[2]))
    }

    /// Response to `currentFaceRequest`.
    public static func parseCurrentFace(_ m: [UInt8]) -> Selection? {
        guard isResponse(m, id: 2) else { return nil }
        return parseSelection(m)
    }

    /// Response to `setCurrentFaceRequest`.
    public static func parseSetCurrentFaceResponse(_ m: [UInt8]) -> Selection? {
        guard isResponse(m, id: 3) else { return nil }
        return parseSelection(m)
    }

    private static func parseSelection(_ m: [UInt8]) -> Selection? {
        guard m.count == 5 else { return nil }
        var id: Int?, sampler: Int?
        for i in stride(from: 1, to: 5, by: 2) {
            switch m[i] {
            case 4:
                guard id == nil else { return nil }
                id = Int(m[i + 1])
            case 29:
                guard sampler == nil else { return nil }
                sampler = Int(m[i + 1])
            default:
                return nil
            }
        }
        guard let id, let sampler else { return nil }
        return Selection(wireId: id, sampler: sampler)
    }

    static func parseEntries(_ m: [UInt8], start: Int, count: Int) -> [Face]? {
        guard count <= 100 else { return nil }
        var off = start
        var out: [Face] = []
        for _ in 0..<count {
            guard off + 2 <= m.count, m[off] == 24 else { return nil }
            off += 1
            let fields = Int(m[off]); off += 1
            guard (1...32).contains(fields) else { return nil }
            var seen = Set<UInt8>()
            var id: Int?, sampler: Int?, name: String?, current = false
            for _ in 0..<fields {
                guard off + 2 <= m.count else { return nil }
                let field = m[off]; off += 1
                guard seen.insert(field).inserted else { return nil }
                let value = Int(m[off]); off += 1
                switch field {
                case 5, 6, 7, 17, 19:   // version, name, description, widgets, background: length + bytes
                    guard off + value <= m.count else { return nil }
                    if field == 6 {
                        var text = String(decoding: m[off..<(off + value)], as: UTF8.self)
                        while text.hasSuffix("\u{0}") { text.removeLast() }
                        text = text.trimmingCharacters(in: .whitespaces)
                        name = text.isEmpty ? nil : text
                    }
                    off += value
                case 4, 8...16, 18, 29, 30:
                    if field == 4 { id = value }
                    if field == 8 || field == 29 {
                        if let s = sampler, s != value { return nil }
                        sampler = value
                    }
                    if field == 11 {
                        guard value <= 1 else { return nil }
                        current = value == 1
                    }
                default:
                    return nil
                }
            }
            guard let wire = id, let style = sampler else { return nil }
            var fullId = wire
            if let name, let n = namedId(name) {
                // The band sends the low byte as the id; the name keeps all five digits. Both must agree.
                guard (1...99_999).contains(n), n & 0xff == wire else { return nil }
                fullId = n
            }
            out.append(Face(faceId: fullId, sampler: style, name: name, current: current))
        }
        guard off == m.count,
              Set(out.map(\.id)).count == count,
              out.filter(\.current).count <= 1 else { return nil }
        return out
    }

    /// "wf_name-" followed by exactly five ASCII digits.
    public static func namedId(_ name: String) -> Int? {
        let prefix = "wf_name-"
        guard name.hasPrefix(prefix) else { return nil }
        let digits = name.dropFirst(prefix.count)
        guard digits.count == 5, digits.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return Int(digits)
    }
}
