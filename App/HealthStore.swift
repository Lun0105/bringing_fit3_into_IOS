// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine
import UIKit
import Fit3Kit

/// Keeps the health records the band sends, on this iPhone only, and builds what the app shows.
///
/// Records are saved before the band is acknowledged, so nothing is lost if the app is closed.
/// Every record has a stable identifier, so a record the band sends twice is stored once.
/// On disk there is one file per UTC day (the day of the record's own start time), so a sync only
/// rewrites the few days it touched. Used on the main queue only.
final class HealthStore: ObservableObject {
    static let shared = HealthStore()

    /// Changes whenever stored records change; views use it to rebuild their summaries.
    @Published private(set) var revision = 0
    @Published private(set) var lastRecordsAt: Date?
    @Published private(set) var recordCount = 0
    @Published private(set) var loadError: String?

    static let retentionDays = 90

    /// Daily step goal for the ring.
    @Published var stepGoal: Int {
        didSet { UserDefaults.standard.set(stepGoal, forKey: "health.stepGoal") }
    }
    /// Age for heart rate zones; nil until the user sets it.
    @Published var age: Int? {
        didSet { UserDefaults.standard.set(age ?? 0, forKey: "health.age") }
    }

    private var records: [String: HealthRecord] = [:]
    private var unreadableDays = Set<Int>()
    private var cache: [Date: DaySummary] = [:]
    private var trendCache: [Date: DayTrend] = [:]
    private var dayIndex: [Int: [HealthRecord]]?
    private let log = Logbook.shared

    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("health", isDirectory: true)
    }

    private init() {
        lastRecordsAt = UserDefaults.standard.object(forKey: "health.lastRecordsAt") as? Date
        let goal = UserDefaults.standard.integer(forKey: "health.stepGoal")
        stepGoal = goal > 0 ? goal : 6000
        let savedAge = UserDefaults.standard.integer(forKey: "health.age")
        age = savedAge > 0 ? savedAge : nil
        load()
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.unreadableDays.isEmpty else { return }
            self.load()
        }
    }

    // MARK: Records from the band

    /// Saves records durably. Throws if they could not be written; the caller must then NOT
    /// acknowledge the batch, so the band sends it again later.
    func persist(_ incoming: [HealthRecord]) throws {
        let now = Date()
        let cutoff = now.addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        // A band with a wrong clock must not create future data; very old data is not kept.
        let accepted = incoming.filter { $0.latestDate <= now.addingTimeInterval(5 * 60) && $0.latestDate >= cutoff }

        // A day file that could not be read must not be overwritten with only the new records.
        if !unreadableDays.isEmpty { load() }

        var next = records
        var dirty = Set<Int>()
        var changed = 0
        for record in accepted {
            let id = record.syncIdentifier
            let old = next[id]
            var single = old.map { [id: $0] } ?? [:]
            guard HealthRecordMerge.merge([record], into: &single) > 0 else { continue }
            next[id] = record
            changed += 1
            dirty.insert(Self.fileDay(record))
            if let old { dirty.insert(Self.fileDay(old)) }   // keep an old copy from staying in another file
        }

        if !dirty.isEmpty {
            let blocked = dirty.intersection(unreadableDays)
            guard blocked.isEmpty else { throw HealthStoreError.storeLocked }
            try write(days: dirty, from: next)
            records = next
            cache = [:]
            trendCache = [:]
            dayIndex = nil
            revision += 1
            recordCount = records.count
            log.add("健康資料：收到 \(incoming.count) 筆，新增或更新 \(changed) 筆")
        }
        if !incoming.isEmpty {
            lastRecordsAt = now
            UserDefaults.standard.set(now, forKey: "health.lastRecordsAt")
        }
    }

    // MARK: Reading

    /// The summary of one local day.
    func summary(for day: Date) -> DaySummary {
        let start = Calendar.current.startOfDay(for: day)
        if let hit = cache[start] { return hit }
        // Records are indexed by the UTC day of their start. Sleep that ends on this day can start
        // up to 36 hours earlier, so look from three days before to one day after.
        let index = currentIndex()
        let first = Self.utcDay(start.addingTimeInterval(-3 * 86_400))
        let last = Self.utcDay(start.addingTimeInterval(2 * 86_400))
        let nearby = (first...last).flatMap { index[$0] ?? [] }
        let result = HealthDaySummarizer.summary(of: nearby, day: start, calendar: .current)
        cache[start] = result
        return result
    }

    /// Trend points for every local day in `[from, to]`.
    func trends(from: Date, to: Date) -> [DayTrend] {
        let calendar = Calendar.current
        var out: [DayTrend] = []
        var day = calendar.startOfDay(for: from)
        let end = calendar.startOfDay(for: to)
        while day <= end {
            if let hit = trendCache[day] {
                out.append(hit)
            } else {
                let trend = DayTrend(summary(for: day))
                trendCache[day] = trend
                out.append(trend)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    private func currentIndex() -> [Int: [HealthRecord]] {
        if let dayIndex { return dayIndex }
        var built: [Int: [HealthRecord]] = [:]
        for record in records.values { built[Self.fileDay(record), default: []].append(record) }
        dayIndex = built
        return built
    }

    private static func utcDay(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 86_400)) }

    /// The oldest local day that still has records, for the day picker.
    var earliestDay: Date? {
        records.values.map(\.latestDate).min().map { Calendar.current.startOfDay(for: $0) }
    }

    // MARK: Disk

    private static func fileDay(_ record: HealthRecord) -> Int {
        let anchor: Date
        switch record {
        case .steps(let s): anchor = s.start
        case .heartRate(let v), .spo2(let v), .stress(let v): anchor = v.date
        case .sleep(let e): anchor = e.start
        case .sleepStage(let s): anchor = s.start
        }
        return utcDay(anchor)
    }

    private func fileURL(day: Int) -> URL { directory.appendingPathComponent("day-\(day).json") }

    private func write(days: Set<Int>, from store: [String: HealthRecord]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var byDay: [Int: [HealthRecord]] = [:]
        for record in store.values {
            let day = Self.fileDay(record)
            if days.contains(day) { byDay[day, default: []].append(record) }
        }
        let encoder = JSONEncoder()
        for day in days {
            let url = fileURL(day: day)
            guard let list = byDay[day], !list.isEmpty else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            // Readable after the first unlock, so records can be stored while the phone is locked.
            try encoder.encode(list).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func load() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let oldest = Int(floor(Date().timeIntervalSince1970 / 86_400)) - Self.retentionDays - 2
        let decoder = JSONDecoder()
        var loaded: [String: HealthRecord] = [:]
        var unreadable = Set<Int>()
        for name in names where name.hasPrefix("day-") && name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            guard let day = Int(name.dropFirst(4).dropLast(5)) else { continue }
            if day < oldest {
                try? fm.removeItem(at: url)
                continue
            }
            do {
                let list = try decoder.decode([HealthRecord].self, from: Data(contentsOf: url))
                HealthRecordMerge.merge(list, into: &loaded)
            } catch {
                unreadable.insert(day)
            }
        }
        records = loaded
        unreadableDays = unreadable
        recordCount = loaded.count
        cache = [:]
        trendCache = [:]
        dayIndex = nil
        if unreadable.isEmpty {
            loadError = nil
        } else {
            // Most likely the phone has not been unlocked since it restarted; tried again on unlock.
            loadError = "有 \(unreadable.count) 天的健康資料暫時讀不到"
            log.add("⚠️ 健康資料：\(unreadable.count) 個檔案讀取失敗")
        }
        revision += 1
    }
}

enum HealthStoreError: LocalizedError {
    case storeLocked
    var errorDescription: String? { "健康資料檔暫時無法讀取（手機重新開機後尚未解鎖？）" }
}
