// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine

/// In-memory protocol / event log (newest last). Shown in the app and shareable for debugging.
final class Logbook: ObservableObject {
    static let shared = Logbook()

    @Published private(set) var lines: [String] = []
    /// Enough for a whole night of syncs plus the morning, when the band sends sleep late.
    private let maxLines = 5000
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    func add(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)"
        if Thread.isMainThread {
            append(line)
        } else {
            DispatchQueue.main.async { self.append(line) }
        }
    }

    func clear() { lines.removeAll() }

    var text: String { lines.joined(separator: "\n") }

    private func append(_ line: String) {
        lines.append(line)
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
    }
}
