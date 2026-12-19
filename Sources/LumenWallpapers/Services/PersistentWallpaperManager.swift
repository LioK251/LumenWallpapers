import AppKit
import CryptoKit
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum PersistentWallpaperManager {
    @MainActor
    static func apply(wallpaper: Wallpaper, display: String) async throws {
        if wallpaper.kind == .video, let url = wallpaper.url,
           LockScreenVideoManager().isConfigured(videoURL: url), LockScreenVideoManager.isSelected { return }
        let url = try await prepare(wallpaper: wallpaper)
        try apply(imageURL: url, display: display)
    }

    static func prepare(wallpaper: Wallpaper) async throws -> URL {
        try await imageURL(for: wallpaper, in: previewDirectory)
    }

    @MainActor
    static func apply(imageURL: URL, display: String) throws {
        NSWorkspace.shared.noteFileSystemChanged(imageURL.path)
        for screen in DesktopWallpaperController.targetScreens(for: display) {
            let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            try NSWorkspace.shared.setDesktopImageURL(imageURL, for: screen, options: options)
        }
    }

    static var previewDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumenWallpapers/PersistentPreviews", isDirectory: true)
    }

    static func imageURL(for wallpaper: Wallpaper, in directory: URL) async throws -> URL {
        let cgImage: CGImage
        if wallpaper.kind == .procedural {
            cgImage = try await MainActor.run {
                let size = CGSize(width: 2560, height: 1440)
                let renderer = ImageRenderer(content: LiveWallpaperCanvas(
                    wallpaper: wallpaper,
                    isPlaying: false,
                    reducedQuality: false,
                    snapshotTime: 0
                ).frame(width: size.width, height: size.height))
                renderer.proposedSize = ProposedViewSize(size)
                renderer.scale = 1
                guard let renderedImage = renderer.nsImage,
                      let tiff = renderedImage.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let renderedCGImage = bitmap.cgImage else {
                    throw CocoaError(.fileWriteUnknown)
                }
                return renderedCGImage
            }
        } else {
            cgImage = try await Task.detached(priority: .userInitiated) {
                try decodeSourceImage(for: wallpaper)
            }.value
        }

        return try await Task.detached(priority: .userInitiated) {
            try writeRevisionPNG(cgImage, in: directory)
        }.value
    }

    static func pruneOldRevisions(in directory: URL = previewDirectory, keeping count: Int = 2) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let dirs = entries.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        guard dirs.count > count else { return }
        let sorted = dirs.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate > rDate
        }
        for stale in sorted.dropFirst(count) {
            try? manager.removeItem(at: stale)
        }
    }

    private static func decodeSourceImage(for wallpaper: Wallpaper) throws -> CGImage {
        if wallpaper.kind == .image {
            guard let url = wallpaper.url,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  let decodedImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(width, height)
                  ] as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return decodedImage
        } else {
            guard let url = wallpaper.url else { throw CocoaError(.fileNoSuchFile) }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 3840, height: 2160)
            do {
                return try generator.copyCGImage(at: .zero, actualTime: nil)
            } catch {
                return try generator.copyCGImage(at: CMTime(seconds: 0.2, preferredTimescale: 600), actualTime: nil)
            }
        }
    }

    private static func writeRevisionPNG(_ image: CGImage, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoded = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(encoded as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
        let data = encoded as Data
        let revision = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let revisionDirectory = directory.appendingPathComponent(revision, isDirectory: true)
        try FileManager.default.createDirectory(at: revisionDirectory, withIntermediateDirectories: true)
        let destination = revisionDirectory.appendingPathComponent("Lumen.png")
        if !FileManager.default.fileExists(atPath: destination.path) {
            try data.write(to: destination, options: .atomic)
        } else {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: revisionDirectory.path)
        }
        pruneOldRevisions(in: directory, keeping: 2)
        return destination
    }
}
