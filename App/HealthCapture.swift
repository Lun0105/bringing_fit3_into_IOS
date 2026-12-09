// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Fit3Kit

/// Keeps health messages the app does not decode (for example sleep raw data, which Samsung
/// Health turns into sleep stages on the phone) in a file, so that their layout can be studied.
/// Main queue only.
final class HealthCapture {
    static let shared = HealthCapture()

    /// The file shared from the log screen.
    static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("health-capture.txt")
    }()

    /// The file is restarted (keeping the newer half) once it grows past this.
    private let maxBytes = 8 * 1024 * 1024

    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f
    }()

    var hasData: Bool {
        ((try? FileManager.default.attributesOfItem(atPath: Self.fileURL.path)[.size]) as? NSNumber)
            .map { $0.intValue > 0 } ?? false
    }

    /// Appends one message as "<time> <label> <hex>".
    func add(_ label: String, _ message: [UInt8]) {
        let line = "\(formatter.string(from: Date())) \(label) \(message.count)B \(message.hex)\n"
        let url = Self.fileURL
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url, options: .atomic)
        }
        trimIfNeeded()
    }

    func clear() {
        try? FileManager.default.removeItem(at: Self.fileURL)
    }

    private func trimIfNeeded() {
        guard let data = try? Data(contentsOf: Self.fileURL), data.count > maxBytes else { return }
        var tail = data.suffix(maxBytes / 2)
        if let newline = tail.firstIndex(of: 0x0A) { tail = tail[tail.index(after: newline)...] }
        try? Data(tail).write(to: Self.fileURL, options: .atomic)
    }
}
