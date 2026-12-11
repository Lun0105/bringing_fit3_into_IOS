import Foundation

/// What was measured during one night, without guessing sleep stages.
///
/// The Fit3 sends no sleep stages: Samsung Health computes them on the phone from the per-minute
/// wrist movement (`SleepMovement`) with an undisclosed algorithm. Checked against six nights of a
/// Samsung Health export, neither wrist movement alone, nor movement with the 10-minute heart rate
/// and the time of night, could reproduce Samsung's awake or stage minutes (Cohen's kappa 0.02–0.09),
/// so this report only states what the band measured.
public struct SleepNightReport: Equatable, Sendable {
    /// A minute counts as moving when the movement value is above this. Over six nights of real
    /// data the values form two clear groups: still minutes around 600–1,000 (median 672,
    /// 75th percentile 1,033) and moving minutes from a few thousand up (80th percentile 2,287).
    public static let movementThreshold: UInt16 = 2000

    /// One entry per minute of the sleep, from its start: true when the wrist moved.
    public let moving: [Bool]
    public let start: Date
    /// Runs of consecutive moving minutes.
    public let movementCount: Int
    public let stillMinutes: Int
    public let longestStillMinutes: Int
    public let lowestHeartRate: Int?
    public let averageHeartRate: Int?
    public let heartRateReadings: Int
    public let lowestSpO2: Int?
    /// Readings below 90 %.
    public let spo2Below90: Int
    /// The median SpO2 of the night, the reference for drops; nil with fewer than
    /// `minimumSpO2Readings` readings.
    public let spo2Baseline: Int?
    /// Runs of consecutive readings at least `spo2DropPoints` below the baseline.
    public let spo2Drops: Int?
    /// Drops per hour of readings (one reading a minute).
    public var spo2DropsPerHour: Double? {
        guard let drops = spo2Drops, spo2Readings > 0 else { return nil }
        return Double(drops) / (Double(spo2Readings) / 60)
    }
    public let spo2Readings: Int

    /// Like the oxygen desaturation index (ODI 3 %): a drop is SpO2 at least 3 points below the
    /// night's own median. The band gives one averaged value a minute, so short dips can be
    /// averaged away; this is not a diagnosis.
    public static let spo2DropPoints = 3
    /// About an hour of per-minute readings; a single summary value is not enough.
    public static let minimumSpO2Readings = 60

    public var minutes: Int { moving.count }
    /// Share of the measured minutes the wrist was still, 0–100.
    public var stillPercent: Int? {
        moving.isEmpty ? nil : Int((Double(stillMinutes) * 100 / Double(moving.count)).rounded())
    }

    /// Builds the report of `episode`. `movement` must belong to it (same id); its minutes past
    /// the end of the episode are left out. Heart rate and SpO2 readings outside the episode are
    /// ignored. Returns nil when there is nothing to report.
    public static func make(episode: SleepEpisode, movement: SleepMovement?,
                            heartRates: [VitalSample], spo2: [VitalSample]) -> SleepNightReport? {
        var moving: [Bool] = []
        var start = episode.start
        if let movement, movement.sleepId == episode.id {
            // Minute i covers [start + i min, start + (i + 1) min); keep those starting in the sleep.
            func index(_ date: Date) -> Int { Int((date.timeIntervalSince(movement.start) / 60).rounded(.up)) }
            let first = max(0, index(episode.start))
            let last = min(movement.movement.count, index(episode.end))
            if first < last {
                moving = movement.movement[first..<last].map { $0 > movementThreshold }
                start = movement.start.addingTimeInterval(60 * Double(first))
            }
        }

        var movementCount = 0, still = 0, run = 0, longest = 0
        var previous = false
        for m in moving {
            if m {
                if !previous { movementCount += 1 }
                run = 0
            } else {
                still += 1
                run += 1
                longest = max(longest, run)
            }
            previous = m
        }

        func inSleep(_ v: VitalSample) -> Bool { v.date >= episode.start && v.date <= episode.end }
        let hr = heartRates.filter(inSleep).map(\.value)
        let o2 = spo2.filter(inSleep).sorted { $0.date < $1.date }.map(\.value)
        if moving.isEmpty && hr.isEmpty && o2.isEmpty { return nil }
        var baseline: Int?, drops: Int?
        if o2.count >= minimumSpO2Readings {
            let sorted = o2.sorted()
            let median = sorted.count % 2 == 1 ? Double(sorted[sorted.count / 2])
                : Double(sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            let b = Int(median.rounded(.down))
            var count = 0, inDrop = false
            for v in o2 {
                let low = v <= b - spo2DropPoints
                if low && !inDrop { count += 1 }
                inDrop = low
            }
            baseline = b
            drops = count
        }
        return SleepNightReport(
            moving: moving, start: start, movementCount: movementCount, stillMinutes: still,
            longestStillMinutes: longest, lowestHeartRate: hr.min(),
            averageHeartRate: hr.isEmpty ? nil : Int((Double(hr.reduce(0, +)) / Double(hr.count)).rounded()),
            heartRateReadings: hr.count,
            lowestSpO2: o2.min(), spo2Below90: o2.filter { $0 < 90 }.count,
            spo2Baseline: baseline, spo2Drops: drops, spo2Readings: o2.count)
    }
}
