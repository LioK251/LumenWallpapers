import SwiftUI
import AppKit
import AVKit
import AVFoundation
import QuickLookThumbnailing
import CryptoKit
import ImageIO

@MainActor
enum WallpaperImageCache {
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    static func image(for url: URL) -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: url as NSURL, cost: estimatedByteCost(of: image))
        return image
    }

    static func clear() {
        cache.removeAllObjects()
    }

    static func estimatedByteCost(of image: NSImage) -> Int {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage.width * cgImage.height * 4
        }
        return max(1, Int(image.size.width * image.size.height * 4))
    }
}

@MainActor
final class ImageThumbnailCache {
    static let shared = ImageThumbnailCache()

    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private var requests: [URL: Task<NSImage?, Never>] = [:]

    func cachedImage(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func image(for url: URL, maxPixelSize: Int = 440) async -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        if let existing = requests[url] {
            return await existing.value
        }

        let task = Task<NSImage?, Never> {
            let cgImage = await Task.detached(priority: .utility) {
                Self.decodeThumbnail(at: url, maxPixelSize: maxPixelSize)
            }.value
            guard let cgImage else { return nil }
            let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            return image
        }
        requests[url] = task
        let image = await task.value
        requests[url] = nil
        if let image {
            cache.setObject(image, forKey: url as NSURL, cost: WallpaperImageCache.estimatedByteCost(of: image))
        }
        return image
    }

    func clear() {
        cache.removeAllObjects()
    }

    nonisolated static func decodeThumbnail(at url: URL, maxPixelSize: Int = 440) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

@MainActor
final class RemoteImageCache {
    static let shared = RemoteImageCache()

    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 128 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()
    private var requests: [URL: Task<NSImage?, Never>] = [:]

    func cachedImage(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        if let existing = requests[url] { return await existing.value }

        let session = self.session
        let task = Task<NSImage?, Never> {
            do {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
                let cgImage = await Task.detached(priority: .utility) { () -> CGImage? in
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: 480
                    ]
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                }.value
                guard let cgImage else { return nil }
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            } catch {
                return nil
            }
        }
        requests[url] = task
        let image = await task.value
        requests[url] = nil
        if let image {
            cache.setObject(image, forKey: url as NSURL, cost: WallpaperImageCache.estimatedByteCost(of: image))
        }
        return image
    }

    func clear() {
        cache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

struct CachedAsyncImage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let url: URL?
    @State private var image: NSImage?
    @State private var failed = false

    init(url: URL?) {
        self.url = url
        _image = State(initialValue: url.flatMap { RemoteImageCache.shared.cachedImage(for: $0) })
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else if failed {
                Color.black.opacity(0.3)
            } else {
                Color.black.opacity(0.2)
                    .overlay(ProgressView().controlSize(.small))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: image != nil)
        .task(id: url) {
            failed = false
            guard let url else {
                image = nil
                failed = true
                return
            }
            if let cached = RemoteImageCache.shared.cachedImage(for: url) {
                image = cached
                return
            }
            image = nil
            let loaded = await RemoteImageCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
            } else {
                failed = true
            }
        }
    }
}

struct ImageThumbnailView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let url: URL
    @State private var image: NSImage?

    init(url: URL) {
        self.url = url
        _image = State(initialValue: ImageThumbnailCache.shared.cachedImage(for: url))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                LinearGradient(colors: [Color(hex: "334155"), Color(hex: "0F172A")], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: image != nil)
        .task(id: url) {
            if let cached = ImageThumbnailCache.shared.cachedImage(for: url) {
                image = cached
                return
            }
            let thumb = await ImageThumbnailCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            image = thumb
        }
    }
}

@MainActor
final class VideoPosterCache {
    static let shared = VideoPosterCache()

    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()
    private var requests: [URL: Task<Void, Never>] = [:]

    nonisolated static func posterURL(for url: URL, in directory: URL) -> URL {
        let values = try? FileManager.default.attributesOfItem(atPath: url.path)
        let revision = "\(url.path)|\(values?[.size] as? Int ?? 0)|\((values?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        let name = SHA256.hash(data: Data(revision.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("png")
    }

    nonisolated static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumenWallpapers/VideoPosters", isDirectory: true)
    }

    func memoryCachedImage(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func cachedImage(for url: URL) -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        let preferences = UserDefaults(suiteName: "com.lumen.wallpapers")
        var image: NSImage?
        if preferences?.string(forKey: "lockScreenVideoSourcePath") == url.path,
           let assetID = preferences?.string(forKey: "lockScreenVideoAerialAssetID"), UUID(uuidString: assetID) != nil {
            let nativePoster = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("com.apple.wallpaper/aerials/thumbnails/\(assetID).png")
            image = NSImage(contentsOf: nativePoster)
        }
        image = image ?? NSImage(contentsOf: Self.posterURL(for: url, in: Self.cacheDirectory))
        if let image {
            cache.setObject(image, forKey: url as NSURL, cost: WallpaperImageCache.estimatedByteCost(of: image))
        }
        return image
    }

    func image(for url: URL) async -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        if let task = requests[url] {
            await task.value
            return cache.object(forKey: url as NSURL)
        }

        let directory = Self.cacheDirectory
        let task = Task<Void, Never> { @MainActor in
            defer { requests[url] = nil }
            let diskData: Data? = await Task.detached(priority: .utility) {
                let preferences = UserDefaults(suiteName: "com.lumen.wallpapers")
                if preferences?.string(forKey: "lockScreenVideoSourcePath") == url.path,
                   let assetID = preferences?.string(forKey: "lockScreenVideoAerialAssetID"),
                   UUID(uuidString: assetID) != nil {
                    let nativePoster = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("com.apple.wallpaper/aerials/thumbnails/\(assetID).png")
                    if let data = try? Data(contentsOf: nativePoster) { return data }
                }
                let poster = Self.posterURL(for: url, in: directory)
                return try? Data(contentsOf: poster)
            }.value

            if let diskData, let image = NSImage(data: diskData) {
                cache.setObject(image, forKey: url as NSURL, cost: WallpaperImageCache.estimatedByteCost(of: image))
                return
            }

            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: 440, height: 264),
                scale: 1,
                representationTypes: .thumbnail
            )
            let png: Data? = await withCheckedContinuation { continuation in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbnail, _ in
                    guard let cgImage = thumbnail?.cgImage else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let bitmap = NSBitmapImageRep(cgImage: cgImage)
                    continuation.resume(returning: bitmap.representation(using: .png, properties: [:]))
                }
            }
            guard let png, let image = NSImage(data: png) else { return }
            cache.setObject(image, forKey: url as NSURL, cost: WallpaperImageCache.estimatedByteCost(of: image))
            await Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? png.write(to: Self.posterURL(for: url, in: directory), options: .atomic)
            }.value
        }
        requests[url] = task
        await task.value
        return cache.object(forKey: url as NSURL)
    }

    func clear() {
        cache.removeAllObjects()
        try? FileManager.default.removeItem(at: Self.cacheDirectory)
    }
}

struct VideoPosterView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let url: URL
    @State private var image: NSImage?

    init(url: URL) {
        self.url = url
        _image = State(initialValue: VideoPosterCache.shared.memoryCachedImage(for: url))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                LinearGradient(colors: [Color(hex: "334155"), Color(hex: "0F172A")], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: image != nil)
        .task(id: url) {
            if let cached = VideoPosterCache.shared.memoryCachedImage(for: url) {
                image = cached
                return
            }
            let poster = await VideoPosterCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            image = poster
        }
    }
}

struct WallpaperMediaView: View {
    let wallpaper: Wallpaper
    let isPlaying: Bool
    let reducedQuality: Bool
    var playbackSpeed: Double = 1.0
    var videoScaleMode: VideoScaleMode = .fill

    var body: some View {
        Group {
            if wallpaper.kind == .procedural {
                LiveWallpaperCanvas(
                    wallpaper: wallpaper,
                    isPlaying: isPlaying,
                    reducedQuality: reducedQuality,
                    playbackSpeed: playbackSpeed
                )
            } else if wallpaper.kind == .video, let url = wallpaper.url {
                VideoWallpaperView(
                    url: url,
                    isPlaying: isPlaying,
                    reducedQuality: reducedQuality,
                    playbackSpeed: playbackSpeed,
                    videoGravity: videoScaleMode.videoGravity
                )
            } else if let url = wallpaper.url {
                Image(nsImage: WallpaperImageCache.image(for: url) ?? NSImage())
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(colors: wallpaper.swiftColors, startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }
}

/// Fills the app window with imported still images.
///
/// The app background is intentionally a full-bleed surface: fitting an unusually wide
/// image (for example, 5000×2237) leaves horizontal bars, so the excess edges are
/// cropped instead of being replaced with a blurred duplicate of the image.
struct WallpaperPreviewImage: View {
    let image: NSImage

    var body: some View {
        GeometryReader { proxy in
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
        }
    }
}

struct LiveWallpaperCanvas: View {
    let wallpaper: Wallpaper
    let isPlaying: Bool
    let reducedQuality: Bool
    var playbackSpeed: Double = 1.0
    var snapshotTime: TimeInterval? = nil

    private var frameInterval: Double {
        reducedQuality ? 1.0 / 15.0 : 1.0 / 24.0
    }

    private var blobCount: Int {
        reducedQuality ? 4 : 8
    }

    var body: some View {
        let colors = wallpaper.swiftColors
        let gradients = colors.map { Gradient(colors: [$0.opacity(0.56), .clear]) }
        let speed = max(0.25, min(2.0, playbackSpeed))
        ZStack {
            StaticWallpaperBackground(colors: colors)
            TimelineView(.animation(minimumInterval: isPlaying ? frameInterval : 3600, paused: !isPlaying)) { context in
                Canvas { graphics, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let t = (snapshotTime ?? context.date.timeIntervalSinceReferenceDate) * speed

                    switch wallpaper.title {
                    case "Aurora Borealis":
                        drawAurora(in: &graphics, size: size, t: t, colors: colors)
                    case "Starfield Drift":
                        drawStarfield(in: &graphics, size: size, t: t, colors: colors, gradients: gradients)
                    case "Neon Horizon":
                        drawNeonHorizon(in: &graphics, size: size, t: t, colors: colors)
                    case "Midnight Rain":
                        drawMidnightRain(in: &graphics, size: size, t: t, colors: colors, gradients: gradients)
                    case "Liquid Obsidian":
                        drawLiquidObsidian(in: &graphics, size: size, t: t, colors: colors)
                    default:
                        drawCloudline(in: &graphics, size: size, t: t, gradients: gradients)
                    }

                    graphics.fill(Path(rect), with: .color(.black.opacity(0.12)))
                }
            }
        }
    }

    private func drawCloudline(in graphics: inout GraphicsContext, size: CGSize, t: Double, gradients: [Gradient]) {
        for index in 0..<blobCount {
            let x = size.width * (0.12 + CGFloat(index % 3) * 0.39) + sin(t * 0.2 + Double(index)) * (reducedQuality ? 48 : 90)
            let y = size.height * (0.18 + CGFloat(index / 3) * 0.32) + cos(t * 0.16 + Double(index)) * (reducedQuality ? 28 : 52)
            let radius = (reducedQuality ? 64 : 80) + CGFloat(index * (reducedQuality ? 6 : 9))
            graphics.fill(
                Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(
                    gradients[index % gradients.count],
                    center: CGPoint(x: x, y: y),
                    startRadius: 0,
                    endRadius: radius
                )
            )
        }
    }

    private func drawAurora(in graphics: inout GraphicsContext, size: CGSize, t: Double, colors: [Color]) {
        let ribbons = reducedQuality ? 3 : 5
        let steps = reducedQuality ? 16 : 28
        for r in 0..<ribbons {
            var path = Path()
            let baseY = size.height * (0.24 + CGFloat(r) * 0.11)
            let amplitude = size.height * (0.06 + CGFloat(r % 2) * 0.03)
            let phase = t * (0.28 + Double(r) * 0.07) + Double(r) * 1.4
            path.move(to: CGPoint(x: 0, y: baseY))
            for step in 0...steps {
                let progress = CGFloat(step) / CGFloat(steps)
                let x = progress * size.width
                let y = baseY + sin(Double(progress) * 4.2 + phase) * amplitude
                    + cos(Double(progress) * 2.1 - phase * 0.6) * (amplitude * 0.45)
                path.addLine(to: CGPoint(x: x, y: y))
            }
            let bandHeight = size.height * 0.24
            for step in stride(from: steps, through: 0, by: -1) {
                let progress = CGFloat(step) / CGFloat(steps)
                let x = progress * size.width
                let y = baseY + bandHeight + sin(Double(progress) * 3.8 + phase * 0.9) * (amplitude * 0.6)
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.closeSubpath()
            let color = colors[r % colors.count]
            graphics.fill(
                path,
                with: .linearGradient(
                    Gradient(colors: [color.opacity(0.04), color.opacity(0.42), color.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: baseY - amplitude),
                    endPoint: CGPoint(x: 0, y: baseY + bandHeight + amplitude)
                )
            )
        }
    }

    private func drawStarfield(in graphics: inout GraphicsContext, size: CGSize, t: Double, colors: [Color], gradients: [Gradient]) {
        for index in 0..<(reducedQuality ? 2 : 4) {
            let x = size.width * (0.2 + CGFloat(index) * 0.22) + sin(t * 0.1 + Double(index)) * 55
            let y = size.height * (0.28 + CGFloat(index % 2) * 0.35) + cos(t * 0.08 + Double(index)) * 35
            let radius = size.width * 0.26
            graphics.fill(
                Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(gradients[index % gradients.count], center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius)
            )
        }
        let starCount = reducedQuality ? 48 : 96
        for i in 0..<starCount {
            let seed = Double(i + 1)
            let depth = 0.35 + (seed.truncatingRemainder(dividingBy: 5) / 5.0) * 0.65
            let rawX = (sin(seed * 12.9898) * 43758.5453).truncatingRemainder(dividingBy: 1.0)
            let rawY = (sin(seed * 78.233) * 24634.6345).truncatingRemainder(dividingBy: 1.0)
            let baseX = abs(rawX)
            let baseY = abs(rawY)
            let x = ((baseX + t * 0.012 * depth).truncatingRemainder(dividingBy: 1.0)) * size.width
            let y = baseY * size.height
            let twinkle = 0.45 + 0.55 * sin(t * (1.2 + depth) + seed)
            let radius = CGFloat(0.9 + depth * 1.5)
            graphics.fill(
                Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                with: .color(Color.white.opacity(0.25 + twinkle * 0.65))
            )
        }
    }

    private func drawNeonHorizon(in graphics: inout GraphicsContext, size: CGSize, t: Double, colors: [Color]) {
        let horizonY = size.height * 0.58
        let accent = colors.last ?? Color(hex: "F43F5E")
        let primary = colors.first ?? Color(hex: "6366F1")

        // Glowing sun disc
        let sunRadius = min(size.width, size.height) * 0.19
        let sunCenter = CGPoint(x: size.width * 0.5, y: horizonY - sunRadius * 0.25)
        graphics.fill(
            Path(ellipseIn: CGRect(x: sunCenter.x - sunRadius, y: sunCenter.y - sunRadius, width: sunRadius * 2, height: sunRadius * 2)),
            with: .linearGradient(
                Gradient(colors: [accent.opacity(0.85), primary.opacity(0.65)]),
                startPoint: CGPoint(x: sunCenter.x, y: sunCenter.y - sunRadius),
                endPoint: CGPoint(x: sunCenter.x, y: horizonY)
            )
        )

        // Perspective grid below horizon
        let floorRect = CGRect(x: 0, y: horizonY, width: size.width, height: size.height - horizonY)
        graphics.fill(
            Path(floorRect),
            with: .linearGradient(
                Gradient(colors: [Color(hex: "0B0820").opacity(0.92), Color(hex: "050311").opacity(0.98)]),
                startPoint: CGPoint(x: 0, y: horizonY),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )

        let hLines = reducedQuality ? 8 : 14
        let scroll = (t * 0.35).truncatingRemainder(dividingBy: 1.0)
        for i in 0..<hLines {
            let p = (Double(i) + scroll) / Double(hLines)
            let eased = p * p
            let y = horizonY + CGFloat(eased) * (size.height - horizonY)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            graphics.stroke(line, with: .color(accent.opacity(0.18 + eased * 0.38)), lineWidth: 1.1)
        }

        let vLines = reducedQuality ? 10 : 18
        let centerX = size.width * 0.5
        for i in -vLines / 2 ... vLines / 2 {
            let spread = CGFloat(i) / CGFloat(vLines / 2)
            var line = Path()
            line.move(to: CGPoint(x: centerX + spread * size.width * 0.12, y: horizonY))
            line.addLine(to: CGPoint(x: centerX + spread * size.width * 1.15, y: size.height))
            graphics.stroke(line, with: .color(primary.opacity(0.28)), lineWidth: 1.0)
        }

        // Horizon glow line
        var horizon = Path()
        horizon.move(to: CGPoint(x: 0, y: horizonY))
        horizon.addLine(to: CGPoint(x: size.width, y: horizonY))
        graphics.stroke(horizon, with: .color(accent.opacity(0.75)), lineWidth: 2)
    }

    private func drawMidnightRain(in graphics: inout GraphicsContext, size: CGSize, t: Double, colors: [Color], gradients: [Gradient]) {
        for index in 0..<(reducedQuality ? 3 : 6) {
            let x = size.width * (0.14 + CGFloat(index) * 0.16) + sin(t * 0.15 + Double(index)) * 24
            let y = size.height * (0.68 + CGFloat(index % 2) * 0.12)
            let radius: CGFloat = 54 + CGFloat(index * 10)
            graphics.fill(
                Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(gradients[index % gradients.count], center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius)
            )
        }
        let drops = reducedQuality ? 45 : 95
        for i in 0..<drops {
            let seed = Double(i + 1)
            let speed = 0.45 + (seed.truncatingRemainder(dividingBy: 4) / 4.0) * 0.55
            let rawX = abs((sin(seed * 19.19) * 15485.12).truncatingRemainder(dividingBy: 1.0))
            let rawY = abs((sin(seed * 91.73) * 31942.77).truncatingRemainder(dividingBy: 1.0))
            let progress = (rawY + t * speed).truncatingRemainder(dividingBy: 1.0)
            let x = rawX * size.width - progress * 48
            let y = progress * (size.height + 80) - 40
            let length = CGFloat(16 + speed * 26)
            var streak = Path()
            streak.move(to: CGPoint(x: x, y: y))
            streak.addLine(to: CGPoint(x: x - 4, y: y + length))
            graphics.stroke(streak, with: .color(Color.white.opacity(0.08 + speed * 0.16)), lineWidth: 1.0)
        }
    }

    private func drawLiquidObsidian(in graphics: inout GraphicsContext, size: CGSize, t: Double, colors: [Color]) {
        let count = reducedQuality ? 4 : 7
        for i in 0..<count {
            let angle = t * (0.18 + Double(i) * 0.03) + Double(i) * 1.1
            let x = size.width * 0.5 + cos(angle) * size.width * 0.28
            let y = size.height * 0.5 + sin(angle * 0.8) * size.height * 0.24
            let radius = min(size.width, size.height) * (0.28 + CGFloat(i % 3) * 0.07)
            let color = colors[i % colors.count]
            graphics.fill(
                Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(
                    Gradient(colors: [color.opacity(0.42), color.opacity(0.06), .clear]),
                    center: CGPoint(x: x, y: y),
                    startRadius: 0,
                    endRadius: radius
                )
            )
        }
    }
}

private struct StaticWallpaperBackground: View {
    let colors: [Color]

    var body: some View {
        Canvas { graphics, size in
            let rect = CGRect(origin: .zero, size: size)
            graphics.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: colors.map { $0.opacity(0.9) }),
                    startPoint: CGPoint(x: 0, y: size.height),
                    endPoint: CGPoint(x: size.width, y: 0)
                )
            )
        }
    }
}

struct VideoWallpaperView: View {
    let url: URL
    let isPlaying: Bool
    let reducedQuality: Bool
    var playbackSpeed: Double = 1.0
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill
    var onReady: (() -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if videoGravity == .resizeAspectFill {
                    VideoPosterView(url: url)
                }
                VideoSurface(
                    url: url,
                    isPlaying: isPlaying,
                    reducedQuality: reducedQuality,
                    playbackSpeed: playbackSpeed,
                    videoGravity: videoGravity,
                    onReady: onReady
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }
}

struct VideoSurface: NSViewRepresentable {
    @Environment(\.displayScale) private var displayScale
    let url: URL
    let isPlaying: Bool
    let reducedQuality: Bool
    var playbackSpeed: Double = 1.0
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill
    var onReady: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, reducedQuality: reducedQuality, playbackSpeed: playbackSpeed)
    }

    func makeNSView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView(videoGravity: videoGravity)
        view.playerLayer.player = context.coordinator.player
        view.playerLayer.contentsScale = displayScale
        view.onReady = onReady
        context.coordinator.setPlaying(isPlaying)
        return view
    }

    func updateNSView(_ view: PlayerContainerView, context: Context) {
        view.playerLayer.contentsScale = displayScale
        view.playerLayer.videoGravity = videoGravity
        view.onReady = onReady
        let urlChanged = context.coordinator.update(
            url: url,
            isPlaying: isPlaying,
            reducedQuality: reducedQuality,
            playbackSpeed: playbackSpeed
        )
        if urlChanged {
            view.resetReadinessNotification()
        }
    }

    static func dismantleNSView(_ view: PlayerContainerView, coordinator: Coordinator) {
        coordinator.player.pause()
        view.playerLayer.player = nil
        view.onReady = nil
    }

    final class Coordinator {
        let player = AVQueuePlayer()
        private var looper: AVPlayerLooper?
        private var currentURL: URL
        private var reducedQuality: Bool
        private var playbackSpeed: Double

        init(url: URL, reducedQuality: Bool, playbackSpeed: Double = 1.0) {
            currentURL = url
            self.reducedQuality = reducedQuality
            self.playbackSpeed = Self.clampedSpeed(playbackSpeed)
            player.isMuted = true
            player.actionAtItemEnd = .none
            player.automaticallyWaitsToMinimizeStalling = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = makeLooper(for: url)
        }

        @discardableResult
        func update(url: URL, isPlaying: Bool, reducedQuality: Bool, playbackSpeed: Double = 1.0) -> Bool {
            let speed = Self.clampedSpeed(playbackSpeed)
            var urlChanged = false
            if url != currentURL {
                urlChanged = true
                looper = nil
                player.removeAllItems()
                currentURL = url
                self.reducedQuality = reducedQuality
                self.playbackSpeed = speed
                looper = makeLooper(for: url)
            }
            if reducedQuality != self.reducedQuality {
                self.reducedQuality = reducedQuality
                for item in looper?.loopingPlayerItems ?? [] { configureQuality(item) }
            }
            self.playbackSpeed = speed
            setPlaying(isPlaying)
            return urlChanged
        }

        func setPlaying(_ playing: Bool) {
            if playing {
                let targetRate = Float(playbackSpeed)
                if abs(player.rate - targetRate) > 0.01 {
                    player.playImmediately(atRate: targetRate)
                }
            } else if player.rate != 0 {
                player.pause()
            }
        }

        private func makeLooper(for url: URL) -> AVPlayerLooper {
            let item = AVPlayerItem(url: url)
            configureQuality(item)
            return AVPlayerLooper(player: player, templateItem: item)
        }

        private func configureQuality(_ item: AVPlayerItem) {
            item.preferredPeakBitRate = reducedQuality ? 2_000_000 : 0
            item.preferredMaximumResolution = reducedQuality ? CGSize(width: 1280, height: 720) : .zero
            item.preferredForwardBufferDuration = 2.0
        }

        private static func clampedSpeed(_ speed: Double) -> Double {
            max(0.25, min(2.0, speed))
        }
    }
}

final class PlayerContainerView: NSView {
    let playerLayer = AVPlayerLayer()
    private var hasNotifiedReady = false
    var onReady: (() -> Void)? {
        didSet {
            if onReady != nil, !hasNotifiedReady, playerLayer.isReadyForDisplay {
                hasNotifiedReady = true
                DispatchQueue.main.async { [weak self] in
                    self?.onReady?()
                }
            }
        }
    }
    private var readinessObserver: NSKeyValueObservation?

    func resetReadinessNotification() {
        hasNotifiedReady = false
    }

    private func observeReadiness() {
        readinessObserver = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasNotifiedReady else { return }
                self.hasNotifiedReady = true
                self.onReady?()
            }
        }
    }

    init(videoGravity: AVLayerVideoGravity = .resizeAspectFill) {
        super.init(frame: .zero)
        wantsLayer = true
        playerLayer.videoGravity = videoGravity
        layer?.addSublayer(playerLayer)
        observeReadiness()
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(playerLayer)
        observeReadiness()
    }
    required init?(coder: NSCoder) { nil }
    override func layout() { super.layout(); playerLayer.frame = bounds }
}
