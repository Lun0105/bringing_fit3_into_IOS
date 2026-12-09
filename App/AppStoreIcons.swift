// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import UIKit

/// Fetches an app's icon from the App Store (Apple's public iTunes Search API) on this iPhone, for
/// the band's notification icons. Nothing is bundled with the app: the picture is downloaded when
/// the user asks and kept only on the phone.
enum AppStoreIcons {
    struct App: Identifiable, Equatable {
        let id: Int
        let name: String
        let seller: String
        let artwork: URL
    }

    /// Apps whose icon can be fetched in one go; `name` is the "App 名稱" used in Shortcuts.
    struct Preset {
        let name: String
        let bundleId: String
    }

    static let presets: [Preset] = [
        Preset(name: "LINE", bundleId: "jp.naver.line"),
        Preset(name: "Gmail", bundleId: "com.google.Gmail"),
        Preset(name: "Messenger", bundleId: "com.facebook.Messenger"),
        Preset(name: "Instagram", bundleId: "com.burbn.instagram"),
    ]

    enum Failure: LocalizedError {
        case notFound
        case unreadable

        var errorDescription: String? {
            switch self {
            case .notFound: return "App Store 找不到這個 App"
            case .unreadable: return "無法讀取 App Store 的圖示"
            }
        }
    }

    /// The App Store region of this iPhone's settings (Taiwan if unknown).
    private static var country: String {
        Locale.current.region?.identifier.lowercased() ?? "tw"
    }

    static func search(_ term: String) async throws -> [App] {
        var parts = URLComponents(string: "https://itunes.apple.com/search")!
        parts.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "software"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "10"),
        ]
        return try await fetch(parts)
    }

    static func lookup(bundleId: String) async throws -> App? {
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")!
        parts.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleId),
            URLQueryItem(name: "country", value: country),
        ]
        return try await fetch(parts).first
    }

    /// The preset's app, found by bundle id, or else the first search result for its name.
    static func app(for preset: Preset) async throws -> App {
        if let app = try await lookup(bundleId: preset.bundleId) { return app }
        if let app = try await search(preset.name).first { return app }
        throw Failure.notFound
    }

    /// Downloads the app's icon and frames it for the band.
    static func icon(for app: App) async throws -> UIImage {
        let (data, response) = try await URLSession.shared.data(from: app.artwork)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data: data) else {
            throw Failure.unreadable
        }
        return framed(image)
    }

    /// App Store artwork is a full square; the home screen rounds its corners. The band gets the
    /// same rounded shape with black outside it (the band's background).
    static func framed(_ image: UIImage, side: CGFloat = 224) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            UIColor.black.setFill()
            UIRectFill(rect)
            UIBezierPath(roundedRect: rect, cornerRadius: side * 0.2237).addClip()
            image.draw(in: rect)
        }
    }

    private struct Reply: Decodable {
        struct Item: Decodable {
            let trackId: Int
            let trackName: String
            let sellerName: String?
            let artworkUrl512: String?
            let artworkUrl100: String?
        }
        let results: [Item]
    }

    private static func fetch(_ parts: URLComponents) async throws -> [App] {
        guard let url = parts.url else { throw Failure.notFound }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.notFound }
        return try JSONDecoder().decode(Reply.self, from: data).results.compactMap { item in
            guard let link = item.artworkUrl512 ?? item.artworkUrl100, let artwork = URL(string: link) else { return nil }
            return App(id: item.trackId, name: item.trackName, seller: item.sellerName ?? "", artwork: artwork)
        }
    }
}
