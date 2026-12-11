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
    public let lowestSpO2: Int?
    /// Readings below 90 %.
    public let spo2Below90: Int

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
        let o2 = spo2.filter(inSleep).map(\.value)
        if moving.isEmpty && hr.isEmpty && o2.isEmpty { return nil }
        return SleepNightReport(
            moving: moving, start: start, movementCount: movementCount, stillMinutes: still,
            longestStillMinutes: longest, lowestHeartRate: hr.min(),
            averageHeartRate: hr.isEmpty ? nil : Int((Double(hr.reduce(0, +)) / Double(hr.count)).rounded()),
            lowestSpO2: o2.min(), spo2Below90: o2.filter { $0 < 90 }.count)
    }
}
