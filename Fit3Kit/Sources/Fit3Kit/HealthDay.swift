// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// Turns stored health records into what the app shows for one day.
// Step de-duplication and the sleep rules are ported from Fit3PedometerBackSync.kt and
// Fit3Sleep.kt in yuriyurin/Fit3-App (GPL-3.0-only).
import Foundation

// MARK: - Storing records

public enum HealthRecordMerge {
    /// Adds records to a store keyed by `syncIdentifier`. A re-sent record replaces the stored
    /// one only if it is "better": for a step minute bin, more steps (or the same steps with a
    /// longer duration), as the firmware itself does. Returns how many entries changed.
    @discardableResult
    public static func merge(_ records: [HealthRecord], into store: inout [String: HealthRecord]) -> Int {
        var changed = 0
        for record in records {
            let id = record.syncIdentifier
            if let old = store[id] {
                guard isBetter(record, than: old) else { continue }
            }
            store[id] = record
            changed += 1
        }
        return changed
    }

    static func isBetter(_ new: HealthRecord, than old: HealthRecord) -> Bool {
        if case .steps(let n) = new, case .steps(let o) = old {
            // Same minute bin: keep the greater count; on equal count the re-sent one wins if its
            // duration is not shorter (Fit3PedometerBackSync.kt).
            return n != o && (n.steps > o.steps || (n.steps == o.steps && n.durationMillis >= o.durationMillis))
        }
        return new != old
    }

    /// Removes records older than `cutoff`.
    public static func prune(_ store: inout [String: HealthRecord], olderThan cutoff: Date) {
        store = store.filter { $0.value.latestDate >= cutoff }
    }
}

public extension HealthRecord {
    var latestDate: Date {
        switch self {
        case .steps(let s): return s.end
        case .heartRate(let v), .spo2(let v), .stress(let v): return v.date
        case .sleep(let e): return e.end
        case .sleepStage(let s): return s.end
        case .sleepMovement(let m): return m.start.addingTimeInterval(60 * Double(m.movement.count))
        case .exercise(let e): return e.end
        }
    }
}

// MARK: - One day

public struct DaySummary: Equatable {
    public let day: Date                 // start of the local day
    public let steps: Int
    public let distanceMeters: Double
    public let kilocalories: Double
    public let activeMinutes: Int
    public let hourlySteps: [Int]        // 24 entries, local hours
    public let heartRates: [VitalSample] // sorted by time
    public let spo2: [VitalSample]
    public let stress: [VitalSample]
    public let sleeps: [SleepSummary]    // episodes that END on this day, sorted by start
    public let stepIntervals: [StepInterval]   // starting on this day, sorted by start
    public let sleepWindows: [SleepEpisode]    // every episode overlapping this day (for "awake" checks)
    /// Exercises the band recorded, starting on this day, sorted by start.
    public var exercises: [Exercise] = []

    public var hasAnyData: Bool {
        steps > 0 || !heartRates.isEmpty || !spo2.isEmpty || !stress.isEmpty || !sleeps.isEmpty || !exercises.isEmpty
    }

    /// Sleep of the day; overlapping episodes count once (Fit3Sleep.durationMillis).
    public var totalSleepMinutes: Int {
        let intervals = sleeps.flatMap { s -> [(Date, Date)] in
            s.stagesComplete ? s.stages.filter { $0.kind != .awake }.map { ($0.start, $0.end) }
                             : [(s.episode.start, s.episode.end)]
        }
        return Int(SleepAnalysis.unionSeconds(intervals) / 60)
    }
}

public struct SleepSummary: Equatable {
    public let episode: SleepEpisode
    /// Stages of this episode, clipped to the episode window, sorted by start.
    public let stages: [SleepStage]
    /// True when the stages cover the whole episode without contradictions; only then is awake
    /// time subtracted (otherwise the whole episode counts as sleep).
    public let stagesComplete: Bool
    public let asleepMinutes: Int
    public let awakeMinutes: Int
    public let lightMinutes: Int
    public let deepMinutes: Int
    public let remMinutes: Int
    public let awakenings: Int
    /// Night sleep (midpoint before 10:00 or from 20:00) versus a nap.
    public let isNight: Bool
    /// Wrist movement, heart rate and SpO2 measured during the sleep, if any.
    public var report: SleepNightReport? = nil
}

public enum HealthDaySummarizer {
    /// With `maxHeartRate` (from the user's age), exercise the band missed is found from heart rate
    /// (`ExerciseDetection`); `edits` then changes or removes exercises.
    public static func summary(of records: [HealthRecord], day: Date, calendar: Calendar = .current,
                               maxHeartRate: Int? = nil, edits: ExerciseEdits = ExerciseEdits()) -> DaySummary {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        func inDay(_ d: Date) -> Bool { d >= start && d < end }

        var steps = 0, distance = 0.0, kcal = 0.0, activeMillis = 0
        var hourly = [Int](repeating: 0, count: 24)
        var hr: [VitalSample] = [], o2: [VitalSample] = [], stress: [VitalSample] = []
        var episodes: [SleepEpisode] = []   // stages alone (no episode record yet) are not shown
        var intervals: [StepInterval] = []
        var stages: [SleepStage] = []
        var movements: [String: SleepMovement] = [:]
        var allHR: [VitalSample] = [], allO2: [VitalSample] = []
        var exercises: [Exercise] = []

        var bandSteps: [StepInterval] = [], importedSteps: [StepInterval] = []
        for record in records {
            switch record {
            case .steps(let s) where inDay(s.start):
                if s.importedFrom == nil { bandSteps.append(s) } else { importedSteps.append(s) }
            case .heartRate(let v) where inDay(v.date): hr.append(v)
            case .spo2(let v) where inDay(v.date): o2.append(v)
            case .stress(let v) where inDay(v.date): stress.append(v)
            case .sleep(let e): episodes.append(e)
            case .sleepStage(let s): stages.append(s)
            case .sleepMovement(let m): movements[m.sleepId] = m
            case .exercise(let e) where inDay(e.start): exercises.append(e)
            default: break
            }
            switch record {
            case .heartRate(let v): allHR.append(v)
            case .spo2(let v): allO2.append(v)
            default: break
            }
        }

        // Imported steps (e.g. Samsung Health 10-minute bins) may cover the same walking as the
        // band's own records: an imported bin is left out when any band record overlaps it.
        var bandMinutes = Set<Int64>()
        for s in bandSteps {
            let first = Int64(floor(s.start.timeIntervalSince1970 / 60))
            let last = max(first, Int64(ceil(s.end.timeIntervalSince1970 / 60)) - 1)
            for m in first...min(last, first + 1440) { bandMinutes.insert(m) }
        }
        let keptImports = importedSteps.filter { s in
            let first = Int64(floor(s.start.timeIntervalSince1970 / 60))
            let last = max(first, Int64(ceil(s.end.timeIntervalSince1970 / 60)) - 1)
            return !(first...min(last, first + 1440)).contains { bandMinutes.contains($0) }
        }
        for s in bandSteps + keptImports {
            steps += s.steps
            distance += s.distanceMeters
            kcal += s.kilocalories
            activeMillis += s.durationMillis
            hourly[calendar.component(.hour, from: s.start)] += s.steps
            intervals.append(s)
        }

        let sleeps = episodes
            .filter { inDay($0.end) }
            .sorted { $0.start < $1.start }
            .map { episode -> SleepSummary in
                var s = SleepAnalysis.summarize(episode, allStages: stages, calendar: calendar)
                s.report = SleepNightReport.make(episode: episode, movement: movements[episode.id],
                                                 heartRates: allHR, spo2: allO2)
                return s
            }

        var result = DaySummary(day: start, steps: steps, distanceMeters: distance, kilocalories: kcal,
                          activeMinutes: min(1440, activeMillis / 60_000), hourlySteps: hourly,
                          heartRates: hr.sorted { $0.date < $1.date },
                          spo2: o2.sorted { $0.date < $1.date },
                          stress: stress.sorted { $0.date < $1.date },
                          sleeps: sleeps,
                          stepIntervals: intervals.sorted { $0.start < $1.start },
                          sleepWindows: episodes.filter { $0.start < end && $0.end > start }.sorted { $0.start < $1.start })
        var all = exercises
        if let maxHeartRate {
            all += ExerciseDetection.detect(steps: bandSteps, heartRates: result.heartRates,
                                            maxHeartRate: maxHeartRate, excluding: exercises)
                .filter { inDay($0.start) }
        }
        result.exercises = edits.apply(all).sorted { $0.start < $1.start }
        return result
    }
}

// MARK: - Sleep

public enum SleepAnalysis {
    public static func stages(of episode: SleepEpisode, in all: [SleepStage]) -> [SleepStage] {
        all.filter { $0.sleepId == episode.id && $0.start < episode.end && $0.end > episode.start }
            .map { SleepStage(sleepId: $0.sleepId, start: max($0.start, episode.start),
                              end: min($0.end, episode.end), kind: $0.kind) }
            .sorted { $0.start < $1.start }
    }

    /// Total length of the union of intervals, in seconds.
    public static func unionSeconds(_ intervals: [(Date, Date)]) -> TimeInterval {
        var total: TimeInterval = 0
        var reach = Date.distantPast
        for (a, b) in intervals.filter({ $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
            total += max(0, b.timeIntervalSince(max(a, reach)))
            reach = max(reach, b)
        }
        return total
    }

    public static func isComplete(_ episode: SleepEpisode, stages rows: [SleepStage]) -> Bool {
        guard !rows.isEmpty else { return false }
        var latestEnd: [SleepStage.Kind: Date] = [:]
        for row in rows.sorted(by: { $0.start < $1.start }) {
            if latestEnd.contains(where: { $0.key != row.kind && $0.value > row.start }) { return false }
            latestEnd[row.kind] = max(latestEnd[row.kind] ?? .distantPast, row.end)
        }
        return unionSeconds(rows.map { ($0.start, $0.end) }) == episode.end.timeIntervalSince(episode.start)
    }

    public static func awakenings(_ rows: [SleepStage]) -> Int {
        var reach = Date.distantPast
        var count = 0
        for row in rows.filter({ $0.kind == .awake }).sorted(by: { $0.start < $1.start }) {
            if row.start > reach { count += 1 }
            reach = max(reach, row.end)
        }
        return count
    }

    public static func summarize(_ episode: SleepEpisode, allStages: [SleepStage],
                                 calendar: Calendar = .current) -> SleepSummary {
        let rows = stages(of: episode, in: allStages)
        let complete = isComplete(episode, stages: rows)
        func minutes(_ kind: SleepStage.Kind) -> Int {
            Int(unionSeconds(rows.filter { $0.kind == kind }.map { ($0.start, $0.end) }) / 60)
        }
        let asleepSeconds = complete
            ? unionSeconds(rows.filter { $0.kind != .awake }.map { ($0.start, $0.end) })
            : episode.end.timeIntervalSince(episode.start)
        let midpoint = episode.start.addingTimeInterval(episode.end.timeIntervalSince(episode.start) / 2)
        let hour = calendar.component(.hour, from: midpoint)
        return SleepSummary(episode: episode, stages: rows, stagesComplete: complete,
                            asleepMinutes: Int(asleepSeconds / 60),
                            awakeMinutes: minutes(.awake), lightMinutes: minutes(.light),
                            deepMinutes: minutes(.deep), remMinutes: minutes(.rem),
                            awakenings: awakenings(rows), isNight: hour < 10 || hour >= 20)
    }
}
