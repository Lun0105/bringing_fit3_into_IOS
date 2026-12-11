import Foundation

// Analyses built only from what the band measured. Each states its rule; none is a score.

// MARK: - Night heart rate baseline

public enum NightHeartRateBaseline {
    /// Nights looked back on.
    public static let window = 30
    /// Fewer nights than this give no baseline.
    public static let minimumNights = 7
    /// A night's average this much above the baseline is pointed out.
    public static let notableRise = 5
    /// A night needs this many heart rate readings during sleep to count (the band measures
    /// about every 10 minutes).
    public static let minimumReadings = 3

    /// The median of the last `window` night averages (oldest first), or nil with too few nights.
    public static func baseline(_ previousNights: [Int]) -> Int? {
        let nights = Array(previousNights.suffix(window))
        guard nights.count >= minimumNights else { return nil }
        let sorted = nights.sorted()
        let mid = sorted.count / 2
        let median = sorted.count % 2 == 1 ? Double(sorted[mid]) : Double(sorted[mid - 1] + sorted[mid]) / 2
        return Int(median.rounded())
    }
}

// MARK: - Intensity minutes

public struct IntensityMinutes: Equatable, Sendable {
    public var moderate = 0
    public var vigorous = 0
    /// WHO counts a vigorous minute as two moderate ones (150 moderate minutes a week).
    public var weighted: Int { moderate + 2 * vigorous }

    public init(moderate: Int = 0, vigorous: Int = 0) {
        self.moderate = moderate
        self.vigorous = vigorous
    }
}

public enum IntensityAnalysis {
    /// Steps per minute: about 100 is moderate intensity (≈ 3 METs) and about 130 vigorous
    /// (≈ 6 METs) in adult walking studies (Tudor-Locke et al.).
    public static let moderateCadence = 100
    public static let vigorousCadence = 130
    /// Share of the maximum heart rate for an exercise's minutes: 64 % moderate, 77 % vigorous
    /// (the ACSM ranges).
    public static let moderateHeartRateFraction = 0.64
    public static let vigorousHeartRateFraction = 0.77
    /// WHO: at least 150 moderate (or 75 vigorous) minutes a week.
    public static let weeklyTarget = 150

    /// Minutes of one day. Only the band's own step records count (imported 10-minute totals
    /// cannot show a cadence). With `maxHeartRate`, an exercise's minutes also count by its average
    /// heart rate. A minute counts once, at its highest level.
    public static func minutes(steps: [StepInterval], exercises: [Exercise], maxHeartRate: Int?) -> IntensityMinutes {
        var level: [Int64: Int] = [:]   // minute since 1970 → 1 moderate, 2 vigorous
        func mark(_ start: Date, _ end: Date, _ value: Int) {
            let first = Int64((start.timeIntervalSince1970 / 60).rounded(.down))
            let last = Int64((end.timeIntervalSince1970 / 60).rounded(.up)) - 1
            guard last >= first, last - first < 24 * 60 else { return }
            for m in first...last { level[m] = max(level[m] ?? 0, value) }
        }
        for s in steps where s.importedFrom == nil && s.steps > 0 {
            let minutes = max(1, s.end.timeIntervalSince(s.start) / 60)
            let cadence = Double(s.steps) / minutes
            if cadence >= Double(vigorousCadence) { mark(s.start, s.end, 2) }
            else if cadence >= Double(moderateCadence) { mark(s.start, s.end, 1) }
        }
        if let maxHeartRate, maxHeartRate > 0 {
            for e in exercises {
                guard let hr = e.meanHeartRate else { continue }
                let fraction = Double(hr) / Double(maxHeartRate)
                if fraction >= vigorousHeartRateFraction { mark(e.start, e.end, 2) }
                else if fraction >= moderateHeartRateFraction { mark(e.start, e.end, 1) }
            }
        }
        var out = IntensityMinutes()
        for v in level.values {
            if v == 2 { out.vigorous += 1 } else if v == 1 { out.moderate += 1 }
        }
        return out
    }
}

// MARK: - Sleep regularity

public struct SleepRegularity: Equatable, Sendable {
    /// Standard deviation of the bedtime and the wake time, in minutes.
    public let bedtimeSpread: Int
    public let wakeSpread: Int
    /// Difference between the mid-sleep time of free days (nights before Saturday and Sunday)
    /// and of work days (Roenneberg's "social jetlag"); nil without two nights of each.
    public let socialJetlagMinutes: Int?

    public static let minimumNights = 5

    /// `nights`: wake day (start of day) and that night's timing, as in `DayTrend`.
    public static func make(_ nights: [(day: Date, timing: SleepTiming)],
                            calendar: Calendar = .current) -> SleepRegularity? {
        guard nights.count >= minimumNights else { return nil }
        func sd(_ xs: [Int]) -> Int {
            let mean = Double(xs.reduce(0, +)) / Double(xs.count)
            let variance = xs.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / Double(xs.count)
            return Int(variance.squareRoot().rounded())
        }
        var free: [Double] = [], work: [Double] = []
        for n in nights {
            let mid = Double(n.timing.bedtimeMinutes + n.timing.wakeMinutes) / 2
            let weekday = calendar.component(.weekday, from: n.day)   // 1 Sunday, 7 Saturday
            if weekday == 1 || weekday == 7 { free.append(mid) } else { work.append(mid) }
        }
        var jetlag: Int?
        if free.count >= 2 && work.count >= 2 {
            let f = free.reduce(0, +) / Double(free.count), w = work.reduce(0, +) / Double(work.count)
            jetlag = Int(abs(f - w).rounded())
        }
        return SleepRegularity(bedtimeSpread: sd(nights.map(\.timing.bedtimeMinutes)),
                               wakeSpread: sd(nights.map(\.timing.wakeMinutes)),
                               socialJetlagMinutes: jetlag)
    }
}
