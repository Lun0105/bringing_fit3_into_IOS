import Foundation

/// What a user can say an exercise was. The band only names walking and running; the rest is
/// chosen in the app. Each has a matching Apple Health workout type.
public enum Sport: String, Codable, CaseIterable, Sendable {
    case other, walking, running, tennis, badminton, tableTennis, basketball, soccer, volleyball
    case cycling, hiking, strength
}

/// The user's changes to exercises, by `Exercise.id`: another sport, or removed.
public struct ExerciseEdits: Equatable, Codable, Sendable {
    public var sports: [String: Sport] = [:]
    public var removed: Set<String> = []

    public init(sports: [String: Sport] = [:], removed: Set<String> = []) {
        self.sports = sports
        self.removed = removed
    }

    public var isEmpty: Bool { sports.isEmpty && removed.isEmpty }

    public func apply(_ exercises: [Exercise]) -> [Exercise] {
        exercises.filter { !removed.contains($0.id) }.map { e in
            var e = e
            if let sport = sports[e.id] { e.sport = sport }
            return e
        }
    }
}

/// Finds exercise the band did not record, from steps and heart rate: a walking period (as on the
/// timeline) during which the heart rate stayed at moderate intensity or above. Stop-and-go sports
/// such as tennis have too few steps a minute for the band's own detection, but raise the heart rate.
public enum ExerciseDetection {
    /// A reading at or above this share of the maximum heart rate counts (ACSM moderate intensity).
    public static let heartRateFraction = IntensityAnalysis.moderateHeartRateFraction
    /// Raised readings at most this far apart belong together (one lower reading may sit between,
    /// e.g. a break; the band measures every 10 minutes).
    public static let maxGap: TimeInterval = 20 * 60
    /// The first and last raised reading of an exercise are at least this far apart.
    public static let minimumSpan: TimeInterval = 10 * 60
    /// Half the band's 10-minute interval, added before the first and after the last reading.
    public static let padding: TimeInterval = 5 * 60
    /// Ids of detected exercises start with this.
    public static let idPrefix = "app."

    public static func isDetected(_ exercise: Exercise) -> Bool { exercise.id.hasPrefix(idPrefix) }

    /// `excluding`: the band's exercises; walking periods that overlap one are skipped.
    public static func detect(steps: [StepInterval], heartRates: [VitalSample], maxHeartRate: Int,
                              excluding: [Exercise] = []) -> [Exercise] {
        guard maxHeartRate > 0 else { return [] }
        let threshold = Double(maxHeartRate) * heartRateFraction
        let readings = heartRates.sorted { $0.date < $1.date }
        var out: [Exercise] = []
        for session in ActivitySessions.find(steps) {
            if excluding.contains(where: { $0.start < session.end && $0.end > session.start }) { continue }
            let raised = readings.filter {
                $0.date >= session.start.addingTimeInterval(-padding)
                    && $0.date <= session.end.addingTimeInterval(padding)
                    && Double($0.value) >= threshold
            }
            var groups: [[VitalSample]] = []
            for r in raised {
                if let last = groups.last?.last, r.date.timeIntervalSince(last.date) <= maxGap {
                    groups[groups.count - 1].append(r)
                } else {
                    groups.append([r])
                }
            }
            for group in groups {
                guard let first = group.first, let last = group.last, group.count >= 2,
                      last.date.timeIntervalSince(first.date) >= minimumSpan else { continue }
                let start = max(session.start, first.date.addingTimeInterval(-padding))
                let end = min(session.end, last.date.addingTimeInterval(padding))
                guard end > start else { continue }
                out.append(make(start: start, end: end, firstReading: first.date, steps: steps, readings: readings))
            }
        }
        return out
    }

    private static func make(start: Date, end: Date, firstReading: Date, steps: [StepInterval],
                             readings: [VitalSample]) -> Exercise {
        let inside = steps.filter { $0.start >= start && $0.start < end }
        let hr = readings.filter { $0.date >= start && $0.date <= end }.map(\.value)
        let stepCount = inside.reduce(0) { $0 + $1.steps }
        let meters = inside.reduce(0) { $0 + $1.distanceMeters }
        let kcal = inside.reduce(0) { $0 + $1.kilocalories }
        let mean = hr.isEmpty ? nil : Int((Double(hr.reduce(0, +)) / Double(hr.count)).rounded())
        return Exercise(id: idPrefix + String(Int(firstReading.timeIntervalSince1970)), type: 0,
                        start: start, end: end, activeSeconds: Int(end.timeIntervalSince(start).rounded()),
                        kilocalories: kcal > 0 ? kcal : nil, distanceMeters: meters > 0 ? meters : nil,
                        steps: stepCount > 0 ? stepCount : nil, meanSpeed: nil, maxSpeed: nil,
                        meanCadence: nil, maxCadence: nil, meanHeartRate: mean,
                        minHeartRate: hr.min(), maxHeartRate: hr.max())
    }
}
