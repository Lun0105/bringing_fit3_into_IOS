// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// The band seems to send each night's sleep only once, after it has closed the night. The app
// therefore keeps these SYNC_DATA messages exactly as received, whatever the parser made of
// them, so they can be imported again later. Blood oxygen is kept too: its overnight
// per-minute values sit in a blob (field 175) the parser does not decode yet. One message per line, in the same layout as the
// capture file: "<ISO 8601 time> SYNC_DATA type=<n> <length>B <hex>".
import Foundation

public enum HealthArchive {
    /// Sleep (16), sleep stages (17), blood oxygen (112) and type 139, which arrived once with a
    /// sleep id in it and is assumed to be sleep raw data (kept, not decoded).
    public static let archivedTypes: Set<Int> = [HealthCodec.dataSleep, HealthCodec.dataSleepStage,
                                                 HealthCodec.dataSpO2, 139]

    /// Whether a SYNC_DATA message belongs in the archive.
    public static func shouldArchive(_ message: [UInt8]) -> Bool {
        HealthCodec.dataType(message).map { archivedTypes.contains($0) } ?? false
    }

    /// One archive line, newline included.
    public static func line(date: Date, message: [UInt8], timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        let type = HealthCodec.dataType(message).map { String($0) } ?? "?"
        return "\(formatter.string(from: date)) SYNC_DATA type=\(type) \(message.count)B \(message.hex)\n"
    }

    /// The messages in an archive (or capture) text; lines without a valid hex message are skipped.
    public static func messages(in text: String) -> [[UInt8]] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let last = line.split(separator: " ").last,
                  let bytes = [UInt8](hex: String(last)), !bytes.isEmpty else { return nil }
            return bytes
        }
    }

    /// The health records decoded from every message in an archive text.
    public static func records(in text: String) -> [HealthRecord] {
        messages(in: text).flatMap(HealthCodec.parseRecords)
    }
}
