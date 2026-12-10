// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Fit3Kit

/// Keeps every sleep and blood oxygen message from the band exactly as received, in a file that
/// is never trimmed. The band appears to send a night's data only once, so if decoding or saving
/// ever fails, the night can still be imported again from here. Main queue only.
final class SleepArchive {
    static let shared = SleepArchive()

    /// The file shared from the log screen.
    static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sleep-archive.txt")
    }()

    private let log = Logbook.shared
    /// Messages already in the file (as hex), so a message the band sends again is kept once.
    private lazy var known: Set<String> = {
        guard let text = try? String(contentsOf: Self.fileURL, encoding: .utf8) else { return [] }
        return Set(HealthArchive.messages(in: text).map(\.hex))
    }()

    var hasData: Bool {
        ((try? FileManager.default.attributesOfItem(atPath: Self.fileURL.path)[.size]) as? NSNumber)
            .map { $0.intValue > 0 } ?? false
    }

    /// Appends a sleep message unless it is already archived. Returns whether it was added.
    @discardableResult
    func add(_ message: [UInt8]) -> Bool {
        guard HealthArchive.shouldArchive(message), !known.contains(message.hex) else { return false }
        let data = Data(HealthArchive.line(date: Date(), message: message).utf8)
        let url = Self.fileURL
        do {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            log.add("⚠️ 原始資料無法備份：\(error.localizedDescription)")
            return false
        }
        known.insert(message.hex)
        log.add("已備份原始資料（\(HealthCodec.dataTypeName(HealthCodec.dataType(message)))，\(message.count) bytes）")
        return true
    }

    /// Decodes the whole archive again and saves the records. Records already stored are merged,
    /// not duplicated. The result is written to the log.
    func reimport() {
        guard let text = try? String(contentsOf: Self.fileURL, encoding: .utf8) else {
            log.add("睡眠備份：沒有可匯入的資料")
            return
        }
        let records = HealthArchive.records(in: text)
        do {
            let changed = try HealthStore.shared.persist(records, fromBand: false)
            log.add("睡眠備份：解析出 \(records.count) 筆，新增或更新 \(changed) 筆")
        } catch {
            log.add("⚠️ 睡眠備份無法匯入：\(error.localizedDescription)")
        }
    }
}
