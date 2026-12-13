// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Fit3Kit

/// Made-up data only.
final class ExerciseDetectionTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }()

    private func t(_ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: hour, minute: minute))!
    }

    /// One record a minute from 08:00 for `minutes`, 57 steps, 40 m and 3 kcal each.
    private func walking(minutes: Int = 140) -> [StepInterval] {
        (0..<minutes).map { i in
            let start = t(8, 0).addingTimeInterval(Double(i) * 60)
            return StepInterval(start: start, end: start.addingTimeInterval(60), steps: 57, walkSteps: 57, runSteps: 0,
                                distanceMeters: 40, kilocalories: 3, durationMillis: 60_000)
        }
    }

    /// Readings every 10 minutes from 08:05.
    private func readings(_ values: [Int]) -> [VitalSample] {
        values.enumerated().map { VitalSample(date: t(8, 5).addingTimeInterval(Double($0.offset) * 600), value: $0.element) }
    }

    /// Tennis-like: high from 08:05 to 09:55 with one lower reading (a break) at 08:25, then low.
    private let tennis = [130, 140, 100, 150, 145, 140, 135, 150, 155, 140, 130, 125, 90, 85]

    func testStopAndGoSportWithRaisedHeartRateIsFound() {
        let found = ExerciseDetection.detect(steps: walking(), heartRates: readings(tennis), maxHeartRate: 190)
        XCTAssertEqual(found.count, 1)
        let e = found[0]
        XCTAssertEqual(e.id, "app.\(Int(t(8, 5).timeIntervalSince1970))")
        XCTAssertEqual(e.type, 0)
        XCTAssertTrue(ExerciseDetection.isDetected(e))
        XCTAssertEqual(e.start, t(8, 0))       // 08:05 − 5 minutes
        XCTAssertEqual(e.end, t(10, 0))        // 09:55 + 5 minutes
        XCTAssertEqual(e.activeSeconds, 7200)
        XCTAssertEqual(e.steps, 120 * 57)
        XCTAssertEqual(e.distanceMeters, 4800)
        XCTAssertEqual(e.kilocalories, 360)
        XCTAssertEqual(e.meanHeartRate, 137)   // 1640 / 12
        XCTAssertEqual(e.minHeartRate, 100)
        XCTAssertEqual(e.maxHeartRate, 155)
    }

    func testModerateHeartRateIsNeeded() {
        // 64 % of 190 is 121.6.
        let found = ExerciseDetection.detect(steps: walking(), heartRates: readings(Array(repeating: 121, count: 14)),
                                             maxHeartRate: 190)
        XCTAssertTrue(found.isEmpty)
    }

    func testOneRaisedReadingOrReadingsFarApartAreNotEnough() {
        var values = Array(repeating: 100, count: 14)
        values[3] = 150
        XCTAssertTrue(ExerciseDetection.detect(steps: walking(), heartRates: readings(values), maxHeartRate: 190).isEmpty)
        values[6] = 150   // 30 minutes later: more than 20 minutes apart
        XCTAssertTrue(ExerciseDetection.detect(steps: walking(), heartRates: readings(values), maxHeartRate: 190).isEmpty)
    }

    func testWalkingDuringABandExerciseIsLeftToTheBand() {
        let band = Exercise(id: "band", type: Exercise.walking, start: t(9, 0), end: t(9, 30), activeSeconds: 1800,
                            kilocalories: nil, distanceMeters: nil, steps: nil, meanSpeed: nil, maxSpeed: nil,
                            meanCadence: nil, maxCadence: nil, meanHeartRate: nil, minHeartRate: nil, maxHeartRate: nil)
        let found = ExerciseDetection.detect(steps: walking(), heartRates: readings(tennis), maxHeartRate: 190,
                                             excluding: [band])
        XCTAssertTrue(found.isEmpty)
    }

    func testIdStaysWhenLaterDataArrives() {
        let early = ExerciseDetection.detect(steps: walking(minutes: 60), heartRates: readings(Array(tennis.prefix(6))),
                                             maxHeartRate: 190)
        let late = ExerciseDetection.detect(steps: walking(), heartRates: readings(tennis), maxHeartRate: 190)
        XCTAssertEqual(early.map(\.id), late.map(\.id))
        XCTAssertLessThan(early[0].end, late[0].end)
    }

    func testDaySummaryFindsExerciseAndAppliesEdits() {
        let records = walking().map(HealthRecord.steps) + readings(tennis).map(HealthRecord.heartRate)
        XCTAssertTrue(HealthDaySummarizer.summary(of: records, day: t(0), calendar: cal).exercises.isEmpty)  // no age

        let found = HealthDaySummarizer.summary(of: records, day: t(0), calendar: cal, maxHeartRate: 190).exercises
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].sport)
        let id = found[0].id

        let renamed = HealthDaySummarizer.summary(of: records, day: t(0), calendar: cal, maxHeartRate: 190,
                                                  edits: ExerciseEdits(sports: [id: .tennis]))
        XCTAssertEqual(renamed.exercises.first?.sport, .tennis)
        // The walking period is shown as the exercise, not also as activity.
        XCTAssertFalse(TimelineEvent.timeline(for: renamed).contains {
            if case .activity = $0 { return true } else { return false }
        })

        let removed = HealthDaySummarizer.summary(of: records, day: t(0), calendar: cal, maxHeartRate: 190,
                                                  edits: ExerciseEdits(removed: [id]))
        XCTAssertTrue(removed.exercises.isEmpty)
    }
}
