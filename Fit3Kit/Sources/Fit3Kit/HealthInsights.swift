// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// Derived values the app shows on top of a day summary: heart rate zones, an estimated resting
// heart rate, activity periods, the day's timeline and per-day trend points.
// These are the app's own estimates; the band does not send them.
import Foundation

// MARK: - Heart rate zones

public enum HeartRateZone: Int, CaseIterable, Comparable {
    case rest, warmUp, fatBurn, cardio, hard, peak

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Lower bound as a fraction of the maximum heart rate.
    public var lowerFraction: Double {
        switch self {
        case .rest: return 0
        case .warmUp: return 0.5
        case .fatBurn: return 0.6
        case .cardio: return 0.7
        case .hard: return 0.8
        case .peak: return 0.9
        }
    }
}

public enum HeartRateZones {
    /// The common "220 − age" estimate.
    public static func maxHeartRate(age: Int) -> Int { 220 - age }

    public static func zone(bpm: Int, maxHeartRate: Int) -> HeartRateZone {
        let fraction = Double(bpm) / Double(maxHeartRate)
        return HeartRateZone.allCases.last { fraction >= $0.lowerFraction } ?? .rest
    }

    /// Lowest bpm of a zone (inclusive), rounded up.
    public static func lowerBound(_ zone: HeartRateZone, maxHeartRate: Int) -> Int {
        Int((zone.lowerFraction * Double(maxHeartRate)).rounded(.up))
    }

    /// Estimated seconds in each zone. Each sample stands for the time until the next one, but at
    /// most `window` (the band measures every few minutes; longer gaps mean no measurement).
    public static func timeInZones(_ samples: [VitalSample], maxHeartRate: Int,
                                   window: TimeInterval = 600, until end: Date? = nil) -> [HeartRateZone: TimeInterval] {
        let sorted = samples.sorted { $0.date < $1.date }
        var result: [HeartRateZone: TimeInterval] = [:]
        for (i, sample) in sorted.enumerated() {
            var span = window
            if i + 1 < sorted.count { span = min(span, sorted[i + 1].date.timeIntervalSince(sample.date)) }
            if let end { span = min(span, end.timeIntervalSince(sample.date)) }
            guard span > 0 else { continue }
            result[zone(bpm: sample.value, maxHeartRate: maxHeartRate), default: 0] += span
        }
        return result
    }
}

// MARK: - Resting heart rate

public enum RestingHeartRate {
    /// Average of the `lowest` lowest readings taken while awake and not walking (no steps within
    /// five minutes). Needs at least three such readings. An estimate, not a medical value.
    public static func estimate(heartRates: [VitalSample], sleeps: [SleepEpisode], steps: [StepInterval],
                                lowest: Int = 5, quiet: TimeInterval = 300) -> Int? {
        let candidates = heartRates.filter { hr in
            let asleep = sleeps.contains { hr.date >= $0.start && hr.date <= $0.end }
            let moving = steps.contains {
                $0.steps > 0 && $0.start <= hr.date.addingTimeInterval(quiet) && $0.end >= hr.date.addingTimeInterval(-quiet)
            }
            return !asleep && !moving
        }.map(\.value).sorted()
        guard candidates.count >= 3 else { return nil }
        let picked = candidates.prefix(lowest)
        return Int((Double(picked.reduce(0, +)) / Double(picked.count)).rounded())
    }

    public static func estimate(for day: DaySummary) -> Int? {
        estimate(heartRates: day.heartRates, sleeps: day.sleepWindows, steps: day.stepIntervals)
    }
}

// MARK: - Activity periods and timeline

public struct ActivitySession: Equatable {
    public let start: Date
    public let end: Date
    public let steps: Int
    public let distanceMeters: Double
    public let kilocalories: Double
}

public enum ActivitySessions {
    /// Joins step intervals that are at most `maxGap` apart; keeps periods with at least `minSteps`.
    public static func find(_ intervals: [StepInterval], maxGap: TimeInterval = 300,
                            minSteps: Int = 250) -> [ActivitySession] {
        var out: [ActivitySession] = []
        var current: ActivitySession?
        for s in intervals.filter({ $0.steps > 0 }).sorted(by: { $0.start < $1.start }) {
            if let c = current, s.start.timeIntervalSince(c.end) <= maxGap {
                current = ActivitySession(start: c.start, end: max(c.end, s.end), steps: c.steps + s.steps,
                                          distanceMeters: c.distanceMeters + s.distanceMeters,
                                          kilocalories: c.kilocalories + s.kilocalories)
            } else {
                if let c = current, c.steps >= minSteps { out.append(c) }
                current = ActivitySession(start: s.start, end: s.end, steps: s.steps,
                                          distanceMeters: s.distanceMeters, kilocalories: s.kilocalories)
            }
        }
        if let c = current, c.steps >= minSteps { out.append(c) }
        return out
    }
}

public enum TimelineEvent: Equatable {
    case wake(SleepSummary)          // at the end of a sleep
    case activity(ActivitySession)   // at its start
    case peakHeartRate(VitalSample)
    case exercise(Exercise)          // at its start

    public var date: Date {
        switch self {
        case .wake(let s): return s.episode.end
        case .activity(let a): return a.start
        case .peakHeartRate(let v): return v.date
        case .exercise(let e): return e.start
        }
    }

    /// The day's events in time order. Walking periods found from steps are left out where the
    /// band recorded an exercise at the same time.
    public static func timeline(for day: DaySummary) -> [TimelineEvent] {
        var events: [TimelineEvent] = day.sleeps.map { .wake($0) }
        events += day.exercises.map { .exercise($0) }
        events += ActivitySessions.find(day.stepIntervals)
            .filter { a in !day.exercises.contains { $0.start < a.end && $0.end > a.start } }
            .map { .activity($0) }
        if let peak = day.heartRates.max(by: { $0.value < $1.value }) { events.append(.peakHeartRate(peak)) }
        return events.sorted { $0.date < $1.date }
    }
}

// MARK: - Trends

public struct StageMinutes: Equatable {
    public var awake = 0, rem = 0, light = 0, deep = 0
    public var total: Int { awake + rem + light + deep }
    public init(awake: Int = 0, rem: Int = 0, light: Int = 0, deep: Int = 0) {
        self.awake = awake; self.rem = rem; self.light = light; self.deep = deep
    }
}

/// When the main sleep of a day started and ended, in minutes from the start of that day
/// (the day you woke up). Going to bed at 23:30 the evening before gives −30.
public struct SleepTiming: Equatable {
    public let bedtimeMinutes: Int
    public let wakeMinutes: Int
}

public struct DayTrend: Equatable {
    public let day: Date
    public let steps: Int
    public let distanceMeters: Double
    public let kilocalories: Double
    public let sleepMinutes: Int
    public let mainSleep: SleepTiming?
    /// Only sleeps whose stages are complete.
    public let stages: StageMinutes?
    public let heartRateMin: Int?
    public let heartRateMax: Int?
    public let heartRateAverage: Int?
    public let restingHeartRate: Int?
    /// Average heart rate during the main night sleep (with enough readings).
    public let nightHeartRate: Int?
    public let intensity: IntensityMinutes
    /// Exercises the band recorded that started on this day.
    public let exerciseCount: Int
    public let exerciseMinutes: Int
    public let exerciseDistanceMeters: Double

    /// `maxHeartRate` (from the user's age) lets exercises count toward intensity minutes.
    public init(_ d: DaySummary, maxHeartRate: Int? = nil) {
        day = d.day
        steps = d.steps
        distanceMeters = d.distanceMeters
        kilocalories = d.kilocalories
        sleepMinutes = d.totalSleepMinutes
        let main = d.sleeps.filter(\.isNight).max { $0.asleepMinutes < $1.asleepMinutes }
            ?? d.sleeps.max { $0.asleepMinutes < $1.asleepMinutes }
        mainSleep = main.map {
            SleepTiming(bedtimeMinutes: Int(($0.episode.start.timeIntervalSince(d.day) / 60).rounded(.down)),
                        wakeMinutes: Int(($0.episode.end.timeIntervalSince(d.day) / 60).rounded(.down)))
        }
        let staged = d.sleeps.filter(\.stagesComplete)
        stages = staged.isEmpty ? nil : staged.reduce(into: StageMinutes()) {
            $0.awake += $1.awakeMinutes; $0.rem += $1.remMinutes
            $0.light += $1.lightMinutes; $0.deep += $1.deepMinutes
        }
        let values = d.heartRates.map(\.value)
        heartRateMin = values.min()
        heartRateMax = values.max()
        heartRateAverage = values.isEmpty ? nil : Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
        restingHeartRate = RestingHeartRate.estimate(for: d)
        let night = d.sleeps.filter(\.isNight).max { $0.asleepMinutes < $1.asleepMinutes }
        nightHeartRate = night?.report.flatMap {
            $0.heartRateReadings >= NightHeartRateBaseline.minimumReadings ? $0.averageHeartRate : nil
        }
        intensity = IntensityAnalysis.minutes(steps: d.stepIntervals, exercises: d.exercises, maxHeartRate: maxHeartRate)
        exerciseCount = d.exercises.count
        exerciseMinutes = Int((Double(d.exercises.reduce(0) { $0 + $1.activeSeconds }) / 60).rounded())
        exerciseDistanceMeters = d.exercises.reduce(0) { $0 + ($1.distanceMeters ?? 0) }
    }
}

public struct PeriodStats: Equatable {
    public let averageSteps: Int?          // over days with steps
    public let totalSteps: Int
    public let averageSleepMinutes: Int?   // over days with sleep
    public let averageRestingHeartRate: Int?
    public let averageBedtimeMinutes: Int?
    public let averageWakeMinutes: Int?
    public let regularity: SleepRegularity?
    public let intensity: IntensityMinutes
    public let exerciseCount: Int
    public let exerciseMinutes: Int
    public let exerciseDistanceMeters: Double

    public init(_ days: [DayTrend], calendar: Calendar = .current) {
        func mean(_ xs: [Int]) -> Int? {
            xs.isEmpty ? nil : Int((Double(xs.reduce(0, +)) / Double(xs.count)).rounded())
        }
        totalSteps = days.reduce(0) { $0 + $1.steps }
        averageSteps = mean(days.map(\.steps).filter { $0 > 0 })
        averageSleepMinutes = mean(days.map(\.sleepMinutes).filter { $0 > 0 })
        averageRestingHeartRate = mean(days.compactMap(\.restingHeartRate))
        averageBedtimeMinutes = mean(days.compactMap(\.mainSleep?.bedtimeMinutes))
        averageWakeMinutes = mean(days.compactMap(\.mainSleep?.wakeMinutes))
        regularity = SleepRegularity.make(days.compactMap { d in d.mainSleep.map { (day: d.day, timing: $0) } },
                                          calendar: calendar)
        intensity = days.reduce(into: IntensityMinutes()) {
            $0.moderate += $1.intensity.moderate
            $0.vigorous += $1.intensity.vigorous
        }
        exerciseCount = days.reduce(0) { $0 + $1.exerciseCount }
        exerciseMinutes = days.reduce(0) { $0 + $1.exerciseMinutes }
        exerciseDistanceMeters = days.reduce(0) { $0 + $1.exerciseDistanceMeters }
    }
}
