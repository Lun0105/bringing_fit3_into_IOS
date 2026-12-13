// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import HealthKit
import UIKit
import Combine
import Fit3Kit

/// Writes the health data to Apple Health: steps, walking + running distance, active energy,
/// heart rate, blood oxygen, sleep and the band's exercises (as workouts). Stress, the sleep score,
/// the night report and the app's own estimates
/// (resting heart rate, heart rate zones) have no matching type there and are not written.
///
/// Days are written as the app shows them: local days, with imported steps already left out
/// where the band has its own. Every sample carries a sync identifier (the record's identifier)
/// and a version; a day that changed is written again with a higher version, so Apple Health
/// replaces its samples instead of adding copies. A day is remembered as written only after
/// Apple Health saved it, so an interrupted run continues where it stopped.
@MainActor
final class HealthKitExport: ObservableObject {
    static let shared = HealthKitExport()

    @Published private(set) var enabled: Bool
    @Published private(set) var running = false
    /// Share of days checked in the current run, while it runs.
    @Published private(set) var progress: Double?
    @Published private(set) var status = ""

    private let store = HKHealthStore()
    private let health = HealthStore.shared
    private let log = Logbook.shared
    private var written: [String: String] = [:]     // local day "yyyy-MM-dd" → fingerprint written
    private var version: Int
    private var again = false
    /// Set when a save failed because the iPhone was locked; retried once it is unlocked.
    private var retryWhenUnlocked = false
    private var debounce: DispatchWorkItem?

    private let device = HKDevice(name: "Galaxy Fit3", manufacturer: "Samsung", model: "SM-R390",
                                  hardwareVersion: nil, firmwareVersion: nil, softwareVersion: nil,
                                  localIdentifier: nil, udiDeviceIdentifier: nil)

    static let types: [HKSampleType] = [
        HKQuantityType(.stepCount), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.heartRate), HKQuantityType(.oxygenSaturation), HKCategoryType(.sleepAnalysis),
        HKObjectType.workoutType(),
    ]

    private static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("healthkit-export.json")
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {
        enabled = UserDefaults.standard.bool(forKey: "healthkit.enabled")
        version = UserDefaults.standard.integer(forKey: "healthkit.version")
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            written = saved
        }
        NotificationCenter.default.addObserver(forName: HealthStore.didChange, object: nil, queue: .main) { _ in
            Task { @MainActor in HealthKitExport.shared.scheduleRun() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                               object: nil, queue: .main) { _ in
            Task { @MainActor in
                let me = HealthKitExport.shared
                guard me.retryWhenUnlocked else { return }
                me.retryWhenUnlocked = false
                me.scheduleRun(after: 5)
            }
        }
    }

    /// Call once at launch.
    func start() {
        guard enabled else { return }
        // A type added in a later version (workouts) is asked for once; the others are not asked again.
        if Self.types.contains(where: { store.authorizationStatus(for: $0) == .notDetermined }) {
            Task { @MainActor in
                try? await store.requestAuthorization(toShare: Set(Self.types), read: [])
                scheduleRun(after: 3)
            }
        } else {
            scheduleRun(after: 3)
        }
    }

    // MARK: Switching on and off

    func setEnabled(_ on: Bool) async {
        guard on else {
            enabled = false
            UserDefaults.standard.set(false, forKey: "healthkit.enabled")
            status = "已停止寫入。已經寫入的資料留在「健康」App 裡。"
            return
        }
        guard HKHealthStore.isHealthDataAvailable() else {
            status = "這支裝置不支援 Apple「健康」。"
            return
        }
        do {
            try await store.requestAuthorization(toShare: Set(Self.types), read: [])
        } catch {
            status = "無法要求「健康」權限：\(error.localizedDescription)"
            return
        }
        enabled = true
        UserDefaults.standard.set(true, forKey: "healthkit.enabled")
        run()
    }

    /// Writes every day again (for example after deleting Fit3 Link's data in the Health app).
    func rewriteAll() {
        written = [:]
        saveProgress()
        run()
    }

    // MARK: Running

    private func scheduleRun(after seconds: TimeInterval = 20) {
        guard enabled else { return }
        debounce?.cancel()
        let work = DispatchWorkItem { Task { @MainActor in HealthKitExport.shared.run() } }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func run() {
        guard enabled else { return }
        guard !running else {
            again = true
            return
        }
        running = true
        Task { @MainActor in
            await pass()
            running = false
            progress = nil
            if again {
                again = false
                run()
            }
        }
    }

    private func pass() async {
        let allowed = Self.types.filter { store.authorizationStatus(for: $0) == .sharingAuthorized }
        guard !allowed.isEmpty else {
            status = "沒有寫入權限。請到「健康」App › 右上角頭像 › App › Fit3 Link，打開要寫入的項目。"
            return
        }
        guard let first = health.earliestDay else {
            status = "還沒有健康資料可以寫入。"
            return
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var days: [Date] = []
        var day = first
        while day <= today {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }

        let allowedIds = Set(allowed.map(\.identifier))
        let permissions = allowedIds.sorted().joined(separator: ",")
        version += 1
        UserDefaults.standard.set(version, forKey: "healthkit.version")

        var batch: [HKObject] = []
        var batchDays: [(String, String)] = []
        // Workouts written before whose exercise was removed (or no longer found from heart rate).
        var staleWorkouts: [String] = []
        let workoutsAllowed = allowedIds.contains(HKObjectType.workoutType().identifier)
        var samples = 0, daysWritten = 0

        func flush() async -> Bool {
            if !batch.isEmpty || !staleWorkouts.isEmpty {
                do {
                    if !batch.isEmpty { try await store.save(batch) }
                    if workoutsAllowed && !staleWorkouts.isEmpty {
                        let removed = try await deleteWorkouts(syncIdentifiers: staleWorkouts)
                        if removed > 0 { log.add("從「健康」移除 \(removed) 筆體能訓練") }
                    }
                } catch {
                    status = Self.describe(error)
                    if let error = error as? HKError, error.code == .errorDatabaseInaccessible {
                        retryWhenUnlocked = true
                    }
                    log.add("⚠️ 寫入「健康」失敗：\(error.localizedDescription)")
                    return false
                }
            }
            for (key, print) in batchDays { written[key] = print }
            saveProgress()
            samples += batch.count
            daysWritten += batchDays.filter { !$0.1.hasPrefix("empty") }.count
            batch = []
            batchDays = []
            staleWorkouts = []
            return true
        }

        for (index, day) in days.enumerated() {
            guard enabled else { break }
            let summary = health.summary(for: day)
            let key = Self.dayFormatter.string(from: day)
            let print = Self.fingerprint(summary, permissions: permissions)
            if written[key] != print {
                batch += makeSamples(summary, allowed: allowedIds)
                batchDays.append((key, print))
                let before = Self.exerciseIds(in: written[key] ?? "")
                let now = Set(summary.exercises.map(\.id))
                staleWorkouts += before.subtracting(now).sorted().map { HealthRecord.exercise(Self.placeholder($0)).syncIdentifier }
            }
            if batch.count >= 2000 {
                guard await flush() else { return }
            }
            if index % 20 == 0 {
                progress = Double(index + 1) / Double(days.count)
                await Task.yield()
            }
        }
        guard await flush() else { return }
        let time = Date().formatted(date: .omitted, time: .shortened)
        if samples > 0 {
            status = "\(time) 寫入 \(daysWritten) 天、\(samples.formatted()) 筆資料。"
            log.add("寫入「健康」：\(daysWritten) 天、\(samples) 筆")
        } else {
            status = "\(time) 已是最新。"
        }
    }

    private func saveProgress() {
        guard let data = try? JSONEncoder().encode(written) else { return }
        try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? HKError, error.code == .errorDatabaseInaccessible {
            return "iPhone 鎖定時無法寫入「健康」，解鎖後會再試。"
        }
        return "寫入「健康」失敗：\(error.localizedDescription)"
    }

    /// Changes whenever what would be written for the day changes.
    static func fingerprint(_ s: DaySummary, permissions: String) -> String {
        let hasData = s.steps > 0 || !s.heartRates.isEmpty || !s.spo2.isEmpty || !s.sleeps.isEmpty || !s.exercises.isEmpty
        let sleeps = s.sleeps.map { "\($0.episode.id):\($0.stages.count):\($0.stagesComplete)" }.joined(separator: ",")
        var parts = [hasData ? "v1" : "empty", permissions, "\(s.steps)", "\(s.stepIntervals.count)",
                     "\(Int(s.distanceMeters))", "\(Int(s.kilocalories))", "\(s.heartRates.count)",
                     "\(Int(s.heartRates.last?.date.timeIntervalSince1970 ?? 0))", "\(s.spo2.count)",
                     "\(Int(s.spo2.last?.date.timeIntervalSince1970 ?? 0))", sleeps]
        // Only days with exercises change, so the other days are not written again. The sport and
        // end are included: the user can change the sport, and exercise found from heart rate
        // grows while it goes on.
        if !s.exercises.isEmpty {
            parts.append("ex:" + s.exercises.map { "\($0.id)~\($0.currentSport.rawValue)~\(Int($0.end.timeIntervalSince1970))" }
                .joined(separator: ","))
        }
        return parts.joined(separator: "|")
    }

    /// The exercise ids in a day's fingerprint (older fingerprints list the ids alone).
    static func exerciseIds(in fingerprint: String) -> Set<String> {
        guard let part = fingerprint.split(separator: "|").first(where: { $0.hasPrefix("ex:") }) else { return [] }
        return Set(part.dropFirst(3).split(separator: ",").map { String($0.split(separator: "~").first ?? $0) })
    }

    /// An exercise with only its id, to build its sync identifier.
    private static func placeholder(_ id: String) -> Exercise {
        Exercise(id: id, type: 0, start: Date(), end: Date(), activeSeconds: 0, kilocalories: nil, distanceMeters: nil,
                 steps: nil, meanSpeed: nil, maxSpeed: nil, meanCadence: nil, maxCadence: nil, meanHeartRate: nil,
                 minHeartRate: nil, maxHeartRate: nil)
    }

    /// Deletes this app's workouts with these sync identifiers. Needs only write permission.
    private func deleteWorkouts(syncIdentifiers: [String]) async throws -> Int {
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier,
                                                    allowedValues: syncIdentifiers)
        return try await withCheckedThrowingContinuation { continuation in
            store.deleteObjects(of: HKObjectType.workoutType(), predicate: predicate) { _, count, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: count) }
            }
        }
    }

    // MARK: Samples

    private func metadata(_ id: String) -> [String: Any] {
        [HKMetadataKeySyncIdentifier: id, HKMetadataKeySyncVersion: version]
    }

    private func makeSamples(_ s: DaySummary, allowed: Set<String>) -> [HKObject] {
        var out: [HKObject] = []
        func quantity(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ value: Double,
                      _ start: Date, _ end: Date, _ syncId: String, device: HKDevice?) {
            let type = HKQuantityType(id)
            guard allowed.contains(type.identifier), value.isFinite, value > 0, end >= start else { return }
            out.append(HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: value),
                                        start: start, end: end, device: device, metadata: metadata(syncId)))
        }

        for step in s.stepIntervals where step.end > step.start {
            let id = HealthRecord.steps(step).syncIdentifier
            // Imported Samsung Health steps are all devices merged, not only the band.
            let source = step.importedFrom == nil ? device : nil
            quantity(.stepCount, .count(), Double(step.steps), step.start, step.end, id, device: source)
            quantity(.distanceWalkingRunning, .meter(), step.distanceMeters, step.start, step.end, id + ".distance", device: source)
            quantity(.activeEnergyBurned, .kilocalorie(), step.kilocalories, step.start, step.end, id + ".energy", device: source)
        }
        for v in s.heartRates {
            quantity(.heartRate, HKUnit.count().unitDivided(by: .minute()), Double(v.value), v.date, v.date,
                     HealthRecord.heartRate(v).syncIdentifier, device: device)
        }
        for v in s.spo2 {
            quantity(.oxygenSaturation, .percent(), Double(v.value) / 100, v.date, v.date,
                     HealthRecord.spo2(v).syncIdentifier, device: device)
        }

        let sleepType = HKCategoryType(.sleepAnalysis)
        if allowed.contains(sleepType.identifier) {
            func sleep(_ value: HKCategoryValueSleepAnalysis, _ start: Date, _ end: Date, _ syncId: String) {
                guard end > start else { return }
                out.append(HKCategorySample(type: sleepType, value: value.rawValue, start: start, end: end,
                                            device: device, metadata: metadata(syncId)))
            }
            for night in s.sleeps {
                let e = night.episode
                if night.stagesComplete {
                    // The whole episode as time in bed (this also replaces an earlier "asleep"
                    // sample written before the stages arrived), then each stage.
                    sleep(.inBed, e.start, e.end, "fit3.sleep.\(e.id)")
                    for stage in night.stages {
                        let value: HKCategoryValueSleepAnalysis
                        switch stage.kind {
                        case .awake: value = .awake
                        case .light: value = .asleepCore
                        case .deep: value = .asleepDeep
                        case .rem: value = .asleepREM
                        }
                        sleep(value, stage.start, stage.end, HealthRecord.sleepStage(stage).syncIdentifier)
                    }
                } else {
                    sleep(.asleepUnspecified, e.start, e.end, "fit3.sleep.\(e.id)")
                }
            }
        }

        if allowed.contains(HKObjectType.workoutType().identifier) {
            for e in s.exercises where e.end > e.start {
                let activity: HKWorkoutActivityType
                switch e.currentSport {
                case .other: activity = .other
                case .walking: activity = .walking
                case .running: activity = .running
                case .tennis: activity = .tennis
                case .badminton: activity = .badminton
                case .tableTennis: activity = .tableTennis
                case .basketball: activity = .basketball
                case .soccer: activity = .soccer
                case .volleyball: activity = .volleyball
                case .cycling: activity = .cycling
                case .hiking: activity = .hiking
                case .strength: activity = .traditionalStrengthTraining
                }
                let energy = e.kilocalories.map { HKQuantity(unit: .kilocalorie(), doubleValue: $0) }
                let distance = e.distanceMeters.map { HKQuantity(unit: .meter(), doubleValue: $0) }
                out.append(HKWorkout(activityType: activity, start: e.start, end: e.end,
                                     duration: TimeInterval(e.activeSeconds), totalEnergyBurned: energy,
                                     totalDistance: distance, device: device,
                                     metadata: metadata(HealthRecord.exercise(e).syncIdentifier)))
            }
        }
        return out
    }
}
