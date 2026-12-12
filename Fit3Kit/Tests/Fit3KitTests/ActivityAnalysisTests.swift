// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Fit3Kit

final class ActivityAnalysisTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }()

    /// A local date in Asia/Taipei (March 2026; the 2nd is a Monday).
    private func t(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    private func steps(_ start: Date, _ count: Int, minutes: Double = 1, imported: Bool = false) -> StepInterval {
        var s = StepInterval(start: start, end: start.addingTimeInterval(60 * minutes), steps: count, walkSteps: count,
                             runSteps: 0, distanceMeters: 0, kilocalories: 0, durationMillis: Int(60_000 * minutes))
        if imported { s.importedFrom = "Samsung Health" }
        return s
    }

    private func exercise(_ start: Date, minutes: Double, meanHR: Int?) -> Exercise {
        Exercise(id: "e", type: Exercise.walking, start: start, end: start.addingTimeInterval(60 * minutes),
                 activeSeconds: Int(60 * minutes), kilocalories: nil, distanceMeters: nil, steps: nil, meanSpeed: nil,
                 maxSpeed: nil, meanCadence: nil, maxCadence: nil, meanHeartRate: meanHR, minHeartRate: nil,
                 maxHeartRate: nil)
    }

    // MARK: Night heart rate baseline

    func testNightHeartRateBaseline() {
        XCTAssertNil(NightHeartRateBaseline.baseline([60, 61, 62, 63, 64, 65]))          // 6 nights
        XCTAssertEqual(NightHeartRateBaseline.baseline([60, 62, 58, 70, 61, 59, 63]), 61)
        XCTAssertEqual(NightHeartRateBaseline.baseline([60, 62, 58, 70, 61, 59, 63, 64]), 62)   // 61.5
        // Only the last 30 nights count.
        XCTAssertEqual(NightHeartRateBaseline.baseline(Array(repeating: 100, count: 10) + Array(repeating: 60, count: 30)), 60)
    }

    // MARK: Intensity minutes

    func testIntensityFromCadence() {
        let m = IntensityAnalysis.minutes(steps: [
            steps(t(2, 8), 99),                     // below moderate
            steps(t(2, 8, 1), 100),                 // moderate
            steps(t(2, 8, 2), 129),                 // moderate
            steps(t(2, 8, 3), 130),                 // vigorous
            steps(t(2, 8, 10), 300, minutes: 2),    // 150 a minute: two vigorous minutes
            steps(t(2, 9), 5000, minutes: 10, imported: true),   // imported totals have no cadence
        ], exercises: [], maxHeartRate: nil)
        XCTAssertEqual(m, IntensityMinutes(moderate: 2, vigorous: 3))
        XCTAssertEqual(m.weighted, 8)
    }

    func testIntensityFromExerciseHeartRate() {
        // Maximum 200: 64 % is 128, 77 % is 154.
        let walk = exercise(t(2, 18), minutes: 10, meanHR: 130)
        let run = exercise(t(2, 19), minutes: 5, meanHR: 160)
        let easy = exercise(t(2, 20), minutes: 30, meanHR: 100)
        XCTAssertEqual(IntensityAnalysis.minutes(steps: [], exercises: [walk, run, easy], maxHeartRate: 200),
                       IntensityMinutes(moderate: 10, vigorous: 5))
        // Without an age the heart rate cannot be judged.
        XCTAssertEqual(IntensityAnalysis.minutes(steps: [], exercises: [walk, run], maxHeartRate: nil), IntensityMinutes())

        // A minute counted by cadence and by an exercise counts once, at the higher level.
        let both = IntensityAnalysis.minutes(steps: [steps(t(2, 18), 140), steps(t(2, 18, 1), 105)],
                                             exercises: [walk], maxHeartRate: 200)
        XCTAssertEqual(both, IntensityMinutes(moderate: 9, vigorous: 1))
    }

    // MARK: Sleep regularity

    func testSleepRegularity() {
        func night(_ day: Int, bed: Int, wake: Int) -> (day: Date, timing: SleepTiming) {
            (day: t(day, 0), timing: SleepTiming(bedtimeMinutes: bed, wakeMinutes: wake))
        }
        // Work days (Mon–Fri wake days 2–6): 23:00–07:00. Free days (Sat 7, Sun 8): 01:00–09:00.
        let work = (2...6).map { night($0, bed: -60, wake: 420) }
        let free = [night(7, bed: 60, wake: 540), night(8, bed: 60, wake: 540)]
        let r = SleepRegularity.make(work + free, calendar: cal)
        XCTAssertEqual(r?.socialJetlagMinutes, 120)
        // Bedtimes: five at −60 and two at 60 → mean −25.7, SD 54.2 (wake times likewise).
        XCTAssertEqual(r?.bedtimeSpread, 54)
        XCTAssertEqual(r?.wakeSpread, 54)

        // The same time every night spreads 0; with fewer than two free nights there is no jetlag.
        let steady = SleepRegularity.make((2...6).map { night($0, bed: -30, wake: 400) }, calendar: cal)
        XCTAssertEqual(steady, SleepRegularity(bedtimeSpread: 0, wakeSpread: 0, socialJetlagMinutes: nil))
        XCTAssertNil(SleepRegularity.make(Array(work.prefix(4)), calendar: cal))   // 4 nights
    }

    // MARK: SpO2 drops

    func testSpO2Drops() throws {
        let ep = SleepEpisode(id: "o", start: t(2, 0), end: t(2, 3), score: nil)
        var values = Array(repeating: 97, count: 120)
        values[10] = 93; values[11] = 92; values[12] = 94      // one drop of three minutes
        values[50] = 94                                        // a second drop (97 − 3)
        values[80] = 95                                        // not low enough
        let samples = values.enumerated().map {
            VitalSample(date: t(2, 0).addingTimeInterval(60 * Double($0.offset)), value: $0.element)
        }
        let r = try XCTUnwrap(SleepNightReport.make(episode: ep, movement: nil, heartRates: [], spo2: samples.reversed()))
        XCTAssertEqual(r.spo2Baseline, 97)
        XCTAssertEqual(r.spo2Drops, 2)
        XCTAssertEqual(r.spo2Readings, 120)
        XCTAssertEqual(try XCTUnwrap(r.spo2DropsPerHour), 1.0, accuracy: 0.001)

        // Fewer than 60 readings (for example one summary value a night) give no drop count.
        let few = try XCTUnwrap(SleepNightReport.make(episode: ep, movement: nil, heartRates: [],
                                                      spo2: Array(samples.prefix(59))))
        XCTAssertNil(few.spo2Drops)
        XCTAssertNil(few.spo2DropsPerHour)
    }

    // MARK: Day summary and timeline

    func testExerciseInDaySummaryAndTimeline() {
        let walk = exercise(t(2, 18), minutes: 20, meanHR: 120)
        var records: [HealthRecord] = [.exercise(walk)]
        for m in 0..<20 { records.append(HealthRecord.steps(steps(t(2, 18, m), 110))) }
        for m in 0..<15 { records.append(HealthRecord.steps(steps(t(2, 10, m), 110))) }
        let day = HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal)
        XCTAssertEqual(day.exercises, [walk])
        let events = TimelineEvent.timeline(for: day)
        XCTAssertTrue(events.contains(.exercise(walk)))
        // The walking found from steps at the same time as the exercise is not listed twice.
        let activities = events.compactMap { e -> ActivitySession? in
            if case .activity(let a) = e { return a } else { return nil }
        }
        XCTAssertFalse(activities.contains { $0.start < walk.end && $0.end > walk.start })
        XCTAssertEqual(DayTrend(day).intensity, IntensityMinutes(moderate: 35, vigorous: 0))
        XCTAssertEqual(DayTrend(day).exerciseCount, 1)
        XCTAssertEqual(DayTrend(day).exerciseMinutes, 20)
        XCTAssertEqual(DayTrend(day).exerciseDistanceMeters, 0)   // no distance recorded
    }

    func testExerciseTotalsOverAPeriod() {
        func run(_ id: String, _ start: Date, seconds: Int, meters: Double?) -> HealthRecord {
            .exercise(Exercise(id: id, type: Exercise.running, start: start, end: start.addingTimeInterval(Double(seconds)),
                               activeSeconds: seconds, kilocalories: nil, distanceMeters: meters, steps: nil,
                               meanSpeed: nil, maxSpeed: nil, meanCadence: nil, maxCadence: nil,
                               meanHeartRate: nil, minHeartRate: nil, maxHeartRate: nil))
        }
        let records = [run("a", t(2, 7), seconds: 1_500, meters: 4_000),   // 25 minutes
                       run("b", t(2, 18), seconds: 630, meters: nil),     // 10.5 minutes, no distance
                       run("c", t(4, 7), seconds: 1_800, meters: 5_000)]
        let days = [2, 3, 4].map { DayTrend(HealthDaySummarizer.summary(of: records, day: t($0, 12), calendar: cal)) }
        XCTAssertEqual(days.map(\.exerciseCount), [2, 0, 1])
        XCTAssertEqual(days.map(\.exerciseMinutes), [36, 0, 30])           // 2,130 s → 35.5 → 36
        let stats = PeriodStats(days, calendar: cal)
        XCTAssertEqual(stats.exerciseCount, 3)
        XCTAssertEqual(stats.exerciseMinutes, 66)
        XCTAssertEqual(stats.exerciseDistanceMeters, 9_000)
    }
}
