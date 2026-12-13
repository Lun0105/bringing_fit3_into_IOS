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
/// rewrites the few days it touched. Records are kept until the app is deleted. The files are read
/// in the background when the app starts; anything that changes records reads them first if that
/// has not finished. Used on the main queue only.
final class HealthStore: ObservableObject {
    static let shared = HealthStore()

    /// Changes whenever stored records change; views use it to rebuild their summaries.
    @Published private(set) var revision = 0
    @Published private(set) var lastRecordsAt: Date?
    @Published private(set) var recordCount = 0
    @Published private(set) var loadError: String?
    /// The oldest local day that has records, for the day picker.
    @Published private(set) var earliestDay: Date?

    /// Daily step goal for the ring.
    @Published var stepGoal: Int {
        didSet { UserDefaults.standard.set(stepGoal, forKey: "health.stepGoal") }
    }
    /// Age for heart rate zones; nil until the user sets it.
    @Published var age: Int? {
        didSet {
            UserDefaults.standard.set(age ?? 0, forKey: "health.age")
            // Exercise found from heart rate and intensity minutes depend on the maximum heart rate.
            summariesChanged()
        }
    }
    /// The user's changes to exercises (another sport, removed).
    @Published private(set) var exerciseEdits: ExerciseEdits

    /// The maximum heart rate from the age; without an age no exercise is found from heart rate.
    var maxHeartRate: Int? { age.map { HeartRateZones.maxHeartRate(age: $0) } }

    private var records: [String: HealthRecord] = [:]
    private var unreadableDays = Set<Int>()
    private var cache: [Date: DaySummary] = [:]
    private var trendCache: [Date: DayTrend] = [:]
    private var dayIndex: [Int: [HealthRecord]]?
    private var isLoaded = false
    private let log = Logbook.shared

    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("health", isDirectory: true)
    }

    private init() {
        lastRecordsAt = UserDefaults.standard.object(forKey: "health.lastRecordsAt") as? Date
        let goal = UserDefaults.standard.integer(forKey: "health.stepGoal")
        stepGoal = goal > 0 ? goal : 6000
        let savedAge = UserDefaults.standard.integer(forKey: "health.age")
        age = savedAge > 0 ? savedAge : nil
        exerciseEdits = UserDefaults.standard.data(forKey: "health.exerciseEdits")
            .flatMap { try? JSONDecoder().decode(ExerciseEdits.self, from: $0) } ?? ExerciseEdits()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let contents = Self.readFiles()
            DispatchQueue.main.async { [weak self] in
                // A change made meanwhile already read the files itself, and its result is newer.
                guard let self, !self.isLoaded else { return }
                self.apply(contents)
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.unreadableDays.isEmpty else { return }
            self.load()
        }
    }

    // MARK: Records from the band

    /// Saves records durably. Throws if they could not be written; the caller must then NOT
    /// acknowledge the batch, so the band sends it again later. `fromBand` is false for records
    /// imported again from the sleep archive: they do not count as a new sync. Returns how many
    /// records were added or changed.
    @discardableResult
    func persist(_ incoming: [HealthRecord], fromBand: Bool = true) throws -> Int {
        let now = Date()
        // A band with a wrong clock must not create future data.
        let accepted = incoming.filter { $0.latestDate <= now.addingTimeInterval(5 * 60) }

        // A day file that could not be read must not be overwritten with only the new records.
        if !isLoaded || !unreadableDays.isEmpty { load() }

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
            recordsChanged()
            if fromBand { log.add("健康資料：收到 \(incoming.count) 筆，新增或更新 \(changed) 筆") }
        }
        if fromBand, !incoming.isEmpty {
            lastRecordsAt = now
            UserDefaults.standard.set(now, forKey: "health.lastRecordsAt")
        }
        return changed
    }

    // MARK: Imported records

    /// Adds records imported from another app (e.g. a Samsung Health export). A record that is
    /// already stored stays as it is, and a night of sleep the band already sent keeps the band's
    /// stages. Returns how many records were added.
    func importRecords(_ incoming: [HealthRecord]) throws -> Int {
        if !isLoaded || !unreadableDays.isEmpty { load() }
        guard unreadableDays.isEmpty else { throw HealthStoreError.storeLocked }

        var bandNights = Set<String>()
        for case .sleep(let e) in records.values { bandNights.insert(e.id) }
        let limit = Date().addingTimeInterval(5 * 60)

        var next = records
        var dirty = Set<Int>()
        for record in incoming where record.latestDate <= limit {
            switch record {
            case .sleep(let e) where bandNights.contains(e.id): continue
            case .sleepStage(let s) where bandNights.contains(s.sleepId): continue
            default: break
            }
            let id = record.syncIdentifier
            guard next[id] == nil else { continue }
            next[id] = record
            dirty.insert(Self.fileDay(record))
        }
        let added = next.count - records.count
        if !dirty.isEmpty {
            try write(days: dirty, from: next)
            records = next
            recordsChanged()
        }
        log.add("健康資料匯入：\(incoming.count) 筆，新增 \(added) 筆")
        return added
    }

    // MARK: Exercise edits

    /// Shows the exercise as `sport` from now on.
    func setSport(_ sport: Sport, for exerciseId: String) {
        exerciseEdits.sports[exerciseId] = sport
        saveExerciseEdits()
    }

    /// Hides the exercise (also from Apple Health). The band's records stay stored.
    func removeExercise(_ exerciseId: String) {
        exerciseEdits.removed.insert(exerciseId)
        saveExerciseEdits()
    }

    private func saveExerciseEdits() {
        if let data = try? JSONEncoder().encode(exerciseEdits) {
            UserDefaults.standard.set(data, forKey: "health.exerciseEdits")
        }
        summariesChanged()
    }

    /// Posted on the main queue whenever stored records change, or anything that changes the
    /// summaries built from them (age, exercise edits).
    static let didChange = Notification.Name("HealthStore.didChange")

    private func recordsChanged() {
        dayIndex = nil
        recordCount = records.count
        earliestDay = records.values.map(\.latestDate).min().map { Calendar.current.startOfDay(for: $0) }
        summariesChanged()
    }

    private func summariesChanged() {
        defer { NotificationCenter.default.post(name: Self.didChange, object: nil) }
        cache = [:]
        trendCache = [:]
        revision += 1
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
        let result = HealthDaySummarizer.summary(of: nearby, day: start, calendar: .current,
                                                 maxHeartRate: maxHeartRate, edits: exerciseEdits)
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
                let trend = DayTrend(summary(for: day), maxHeartRate: maxHeartRate)
                trendCache[day] = trend
                out.append(trend)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    /// The usual night heart rate before `day`: the median of up to 30 earlier nights' averages.
    func nightHeartRateBaseline(before day: Date) -> Int? {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        guard let from = calendar.date(byAdding: .day, value: -NightHeartRateBaseline.window, to: start),
              let to = calendar.date(byAdding: .day, value: -1, to: start) else { return nil }
        return NightHeartRateBaseline.baseline(trends(from: from, to: to).compactMap(\.nightHeartRate))
    }

    private func currentIndex() -> [Int: [HealthRecord]] {
        if let dayIndex { return dayIndex }
        var built: [Int: [HealthRecord]] = [:]
        for record in records.values { built[Self.fileDay(record), default: []].append(record) }
        dayIndex = built
        return built
    }

    private static func utcDay(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 86_400)) }

    // MARK: Disk

    private static func fileDay(_ record: HealthRecord) -> Int {
        let anchor: Date
        switch record {
        case .steps(let s): anchor = s.start
        case .heartRate(let v), .spo2(let v), .stress(let v): anchor = v.date
        case .sleep(let e): anchor = e.start
        case .sleepStage(let s): anchor = s.start
        case .sleepMovement(let m): anchor = m.start
        case .exercise(let e): anchor = e.start
        }
        return utcDay(anchor)
    }

    private func fileURL(day: Int) -> URL { Self.directory.appendingPathComponent("day-\(day).json") }

    private func write(days: Set<Int>, from store: [String: HealthRecord]) throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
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

    private struct FileContents {
        var records: [String: HealthRecord] = [:]
        var unreadable = Set<Int>()
    }

    /// Reads every day file. Touches no state, so it can run on any queue.
    private static func readFiles() -> FileContents {
        var out = FileContents()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return out }
        let decoder = JSONDecoder()
        for name in names where name.hasPrefix("day-") && name.hasSuffix(".json") {
            guard let day = Int(name.dropFirst(4).dropLast(5)) else { continue }
            do {
                let list = try decoder.decode([HealthRecord].self,
                                              from: Data(contentsOf: directory.appendingPathComponent(name)))
                HealthRecordMerge.merge(list, into: &out.records)
            } catch {
                out.unreadable.insert(day)
            }
        }
        return out
    }

    private func load() {
        apply(Self.readFiles())
    }

    private func apply(_ contents: FileContents) {
        isLoaded = true
        records = contents.records
        unreadableDays = contents.unreadable
        recordsChanged()
        if contents.unreadable.isEmpty {
            loadError = nil
        } else {
            // Most likely the phone has not been unlocked since it restarted; tried again on unlock.
            loadError = "有 \(contents.unreadable.count) 天的健康資料暫時讀不到"
            log.add("⚠️ 健康資料：\(contents.unreadable.count) 個檔案讀取失敗")
        }
    }
}

enum HealthStoreError: LocalizedError {
    case storeLocked
    var errorDescription: String? { "健康資料檔暫時無法讀取（手機重新開機後尚未解鎖？）" }
}
