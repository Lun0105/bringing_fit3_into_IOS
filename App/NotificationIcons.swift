// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import UIKit
import Combine

/// The app identity and icon the band shows for forwarded notifications.
///
/// iOS does not let an app read other apps' icons, so each app gets a generated icon (a symbol for
/// the built-in sources, a coloured circle with the name's first letter for other apps) unless the
/// user picks a picture or downloads the app's icon from the App Store. Icons that are not square
/// sit on black, the band's background. Each app name gets
/// its own app id, so the band groups notifications by app. Used on the main queue only.
final class NotificationIconStore: ObservableObject {
    static let shared = NotificationIconStore()

    struct Identity: Equatable {
        let name: String
        let appId: Int
        let packageName: String
        var iconURL: String { "APP_ICON_\(appId)" }
    }

    /// Send app icons with notifications.
    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: "icons.enabled") }
    }
    /// App names used in the Shortcuts action, newest first.
    @Published private(set) var appNames: [String]
    /// Changes whenever a picture changes, so previews redraw.
    @Published private(set) var revision = 0

    /// Called with an icon's URL when its picture changed, so the band is told to fetch it again.
    var iconDidChange: ((String) -> Void)?

    private let defaults = UserDefaults.standard
    private var appIds: [String: Int]
    private var pictures: [Int: UIImage] = [:]

    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("icons", isDirectory: true)
    }

    private init() {
        enabled = defaults.object(forKey: "icons.enabled") as? Bool ?? true
        appNames = defaults.stringArray(forKey: "icons.appNames") ?? []
        appIds = defaults.dictionary(forKey: "icons.appIds") as? [String: Int] ?? [:]
    }

    // MARK: Identity

    static func clean(_ name: String?) -> String? {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(40))
    }

    /// The identity of a notification: its custom app name, or else the chosen source app.
    func identity(for n: OutgoingNotification) -> Identity {
        guard let name = Self.clean(n.appName) else { return builtIn(n.app) }
        remember(name)
        return identity(name: name)
    }

    /// The identity of an app name. The names of the built-in sources map to those sources.
    func identity(name: String) -> Identity {
        if let app = ForwardedApp.allCases.first(where: { $0.displayName == name }) { return builtIn(app) }
        let key = name.lowercased()
        let id: Int
        if let known = appIds[key] {
            id = known
        } else {
            let used = Set(appIds.values)
            var next = max(100, (appIds.values.max() ?? 99) + 1)
            if next > 32_000 { next = (100...32_000).first { !used.contains($0) } ?? 100 }
            id = next
            appIds[key] = id
            defaults.set(appIds, forKey: "icons.appIds")
        }
        return Identity(name: name, appId: id, packageName: "com.fit3link.app.\(id)")
    }

    func builtIn(_ app: ForwardedApp) -> Identity {
        Identity(name: app.displayName, appId: app.appId, packageName: app.packageName)
    }

    /// The identity whose icon the band asks for ("APP_ICON_<id>").
    func identity(forURL url: String) -> Identity? {
        guard url.hasPrefix("APP_ICON_"), let id = Int(url.dropFirst(9)) else { return nil }
        if let app = ForwardedApp.allCases.first(where: { $0.appId == id }) { return builtIn(app) }
        let name = appNames.first { appIds[$0.lowercased()] == id }
            ?? appIds.first { $0.value == id }?.key
        return name.map { Identity(name: $0, appId: id, packageName: "com.fit3link.app.\(id)") }
    }

    /// Adds an app name to the list in settings (also before its first notification).
    func remember(_ name: String) {
        guard let name = Self.clean(name), ForwardedApp.allCases.allSatisfy({ $0.displayName != name }) else { return }
        var names = appNames.filter { $0.lowercased() != name.lowercased() }
        names.insert(name, at: 0)
        appNames = Array(names.prefix(50))
        defaults.set(appNames, forKey: "icons.appNames")
    }

    func forget(_ name: String) {
        let identity = identity(name: name)
        setPicture(nil, for: identity)
        appNames.removeAll { $0 == name }
        defaults.set(appNames, forKey: "icons.appNames")
    }

    // MARK: Pictures

    private func pictureURL(_ appId: Int) -> URL { directory.appendingPathComponent("\(appId).png") }

    func picture(for identity: Identity) -> UIImage? {
        if let hit = pictures[identity.appId] { return hit }
        guard let data = try? Data(contentsOf: pictureURL(identity.appId)), let image = UIImage(data: data) else { return nil }
        pictures[identity.appId] = image
        return image
    }

    /// Saves a picture (cropped to the centre square), or removes it with nil.
    func setPicture(_ image: UIImage?, for identity: Identity) {
        let url = pictureURL(identity.appId)
        if let image {
            let side: CGFloat = 224
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
                let scale = max(side / image.size.width, side / image.size.height)
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                                      width: size.width, height: size.height))
            }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? square.pngData()?.write(to: url, options: .atomic)
            pictures[identity.appId] = square
        } else {
            try? FileManager.default.removeItem(at: url)
            pictures[identity.appId] = nil
        }
        revision += 1
        iconDidChange?(identity.iconURL)
    }

    /// The icon as shown on the band: the user's picture, or the generated one.
    func icon(for identity: Identity, size: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let picture = picture(for: identity)
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { _ in
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            // Black wherever the icon is not square (corners, round pictures, transparency).
            UIColor.black.setFill()
            UIRectFill(rect)
            if let picture {
                picture.draw(in: rect)
                return
            }
            if let app = ForwardedApp.allCases.first(where: { $0.appId == identity.appId }) {
                Self.drawBuiltIn(app, in: rect)
                return
            }
            Self.color(for: identity.name).setFill()
            UIBezierPath(ovalIn: rect).fill()
            let letter = identity.name.first.map { String($0).uppercased() } ?? "?"
            let font = UIFont.systemFont(ofSize: size * 0.5, weight: .bold)
            let text = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: UIColor.white])
            let box = text.size()
            text.draw(at: CGPoint(x: (size - box.width) / 2, y: (size - box.height) / 2))
        }
    }

    /// The icon as `size`×`size` RGBA pixels (8 bits each, not premultiplied), top row first.
    func rgba(for identity: Identity, size: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let image = icon(for: identity, size: CGFloat(size)).cgImage,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return pixels }
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                          bytesPerRow: size * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        }
        // Undo premultiplication.
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            guard a > 0, a < 255 else { continue }
            for c in 0..<3 { pixels[i + c] = UInt8(min(255, Int(pixels[i + c]) * 255 / a)) }
        }
        return pixels
    }

    // MARK: Generated icons

    /// The built-in sources: a white symbol on a rounded square in the source's colour.
    private static func drawBuiltIn(_ app: ForwardedApp, in rect: CGRect) {
        let symbol: String
        switch app {
        case .messages: symbol = "message.fill"
        case .mail: symbol = "envelope.fill"
        case .other: symbol = "bell.fill"
        case .test: symbol = "applewatch"
        }
        let side = rect.width
        let base = color(for: app.displayName)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let top = UIColor(hue: hue, saturation: max(0, saturation - 0.15), brightness: min(1, brightness + 0.12), alpha: 1)
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: side * 0.2237)
        guard let context = UIGraphicsGetCurrentContext(),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [top.cgColor, base.cgColor] as CFArray, locations: [0, 1]) else {
            base.setFill()
            shape.fill()
            return
        }
        context.saveGState()
        shape.addClip()
        context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.minY),
                                   end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        context.restoreGState()
        let configuration = UIImage.SymbolConfiguration(pointSize: side * 0.5, weight: .semibold)
        guard let image = UIImage(systemName: symbol, withConfiguration: configuration)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
        let scale = min(side * 0.6 / image.size.width, side * 0.6 / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height))
    }

    private static let knownColors: [String: UInt32] = [
        "line": 0x06C755, "messenger": 0x0084FF, "whatsapp": 0x25D366, "telegram": 0x2AABEE,
        "instagram": 0xE1306C, "gmail": 0xEA4335, "slack": 0x4A154B, "discord": 0x5865F2,
        "訊息": 0x34C759, "郵件": 0x1E88E5, "通知": 0x8E8E93, "fit3 link": 0x5B5BD6,
    ]
    private static let palette: [UInt32] = [0x257DE0, 0xEC4647, 0xF47230, 0x6A4CE2, 0x00B894, 0xD6338B, 0x8A6D3B]

    static func color(for name: String) -> UIColor {
        let rgb = knownColors[name.lowercased()] ?? { () -> UInt32 in
            // A stable hash (String.hashValue changes between launches).
            let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
            return palette[Int(hash % UInt32(palette.count))]
        }()
        return UIColor(red: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                       blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
}
