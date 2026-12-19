import Testing
import Foundation
import AVFoundation
@testable import LumenWallpapers

@MainActor
struct WallpaperRegressionTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LumenTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func section(_ asset: String) throws -> [String: Any] {
        let configuration = try PropertyListSerialization.data(fromPropertyList: ["assetID": asset], format: .binary, options: 0)
        return ["Content": ["Choices": [["Provider": "com.apple.wallpaper.choice.aerials", "Configuration": configuration]]]]
    }

    @Test func rollbackRestoresFilesAndBackups() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original")
        let backup = root.appendingPathComponent("backup")
        let created = root.appendingPathComponent("new")
        try Data("original".utf8).write(to: original)
        try Data("recovery".utf8).write(to: backup)
        #expect(throws: CocoaError.self) {
            try LockScreenVideoManager.withFileRollback(urls: [original, backup, created]) {
                try Data("changed".utf8).write(to: original)
                try FileManager.default.removeItem(at: backup)
                try Data("created".utf8).write(to: created)
                throw CocoaError(.fileWriteUnknown)
            }
        }
        #expect(try Data(contentsOf: original) == Data("original".utf8))
        #expect(try Data(contentsOf: backup) == Data("recovery".utf8))
        #expect(!FileManager.default.fileExists(atPath: created.path))
    }

    @Test func selectionKeepsLegacyAndCurrentStoresInSync() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("Index.plist")
        let current = root.appendingPathComponent("Index_v2.plist")
        let selection = ["SystemDefault": ["Type": "linked", "Linked": try section("apple")]]
        let data = try PropertyListSerialization.data(fromPropertyList: selection, format: .binary, options: 0)
        try data.write(to: legacy)
        #expect(try LockScreenVideoManager.selectionStores(in: root).map(\.url) == [legacy])
        try data.write(to: current)
        #expect(try LockScreenVideoManager.selectionStores(in: root).map(\.url) == [legacy, current])
        try FileManager.default.removeItem(at: legacy)
        #expect(try LockScreenVideoManager.selectionStores(in: root).map(\.url) == [current])
    }

    @Test func distinguishesMissingDeniedCorruptAndUnsupportedStores() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = root.appendingPathComponent("Index.plist")
        #expect(throws: LockScreenVideoError.wallpaperStoreMissing(root)) {
            try LockScreenVideoManager.selectionStores(in: root)
        }
        #expect(throws: LockScreenVideoError.wallpaperStoreDenied(index)) {
            try LockScreenVideoManager.selectionStores(in: root) { _ in throw POSIXError(.EACCES) }
        }
        try Data("not a plist".utf8).write(to: index)
        #expect(throws: LockScreenVideoError.wallpaperStoreCorrupt(index)) {
            try LockScreenVideoManager.selectionStores(in: root)
        }
        let incomplete = ["AllSpacesAndDisplays": ["Type": "linked", "Linked": try section("apple")]]
        let data = try PropertyListSerialization.data(fromPropertyList: incomplete, format: .xml, options: 0)
        try data.write(to: index)
        #expect(throws: LockScreenVideoError.wallpaperStoreUnsupported(index)) {
            try LockScreenVideoManager.selectionStores(in: root)
        }
        #expect(try Data(contentsOf: index) == data)
    }

    @Test func nativeFailureFallsBackOnlyWithAPlayableVideo() async throws {
        let recovery = URL(fileURLWithPath: "/test/Store")
        let warning = try await WallpaperModel.applyNativeVideo {
            throw LockScreenVideoError.wallpaperStoreMissing(recovery)
        } validateSource: {}
        #expect(warning?.contains("Playing on the desktop only") == true)
        #expect(warning?.contains(recovery.path) == true)
        await #expect(throws: LockScreenVideoError.videoMissing) {
            try await WallpaperModel.applyNativeVideo {
                throw LockScreenVideoError.wallpaperStoreMissing(recovery)
            } validateSource: { throw LockScreenVideoError.videoMissing }
        }
        await #expect(throws: CancellationError.self) {
            try await WallpaperModel.applyNativeVideo {
                throw CancellationError()
            } validateSource: { Issue.record("Cancelled selections should not fall back") }
        }
    }

    @Test func librarySearchFiltersOnlyImportedTitlesAndCategories() {
        let builtin = Wallpaper.builtIn("Ocean Glow", "", "", [], "Nature")
        var video = builtin
        video.id = UUID()
        video.kind = .video
        var image = video
        image.id = UUID()
        image.kind = .image
        image.title = "Night Sky"
        image.category = "Space"
        let wallpapers = [builtin, video, image]
        #expect(WallpaperModel.filterLibrary(wallpapers, query: " OCEAN ") == [video])
        #expect(WallpaperModel.filterLibrary(wallpapers, query: "space") == [image])
        #expect(WallpaperModel.filterLibrary(wallpapers, query: "none").isEmpty)
        #expect(WallpaperModel.filterLibrary(wallpapers, query: " \n") == [video, image])
    }

    @Test func preferenceRestoreHonorsOwnershipAndAbsence() {
        let pathKey = "AerialManifestLocalPathOverride"
        let forceKey = "AerialManifestForceLocal"
        let owned: [String: Any] = [pathKey: "/Lumen/entries.json", forceKey: true]
        #expect(LockScreenVideoManager.restoredAerialPreferences(current: owned, previous: [:], catalogPath: "/Lumen/entries.json").isEmpty)
        let other: [String: Any] = [pathKey: "/other/entries.json", forceKey: false]
        let restored = LockScreenVideoManager.restoredAerialPreferences(current: other, previous: owned, catalogPath: "/Lumen/entries.json")
        #expect(restored[pathKey] as? String == "/other/entries.json")
        #expect(restored[forceKey] as? Bool == false)
    }

    @Test func preferenceRollbackRestoresAnAbsentOverride() throws {
        let domain = "LumenRegression-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        #expect(throws: CocoaError.self) {
            try LockScreenVideoManager.withPreferenceRollback(domain: domain) {
                CFPreferencesSetValue("AerialManifestLocalPathOverride" as CFString, "/test/catalog" as CFString,
                    domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                CFPreferencesSetValue("AerialManifestForceLocal" as CFString, true as CFBoolean,
                    domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                throw CocoaError(.fileWriteUnknown)
            }
        }
        #expect(CFPreferencesCopyValue("AerialManifestLocalPathOverride" as CFString, domain as CFString,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost) == nil)
        #expect(CFPreferencesCopyValue("AerialManifestForceLocal" as CFString, domain as CFString,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost) == nil)
    }

    @Test func catalogRebaseUpdatesAppleAndPreservesCustomEntries() {
        let old: [String: Any] = ["version": 1, "assets": [["id": "apple", "name": "old"]], "categories": []]
        let current: [String: Any] = ["version": 2, "assets": [["id": "apple", "name": "new"], ["id": "new-apple"]], "categories": []]
        let custom: [String: Any] = ["version": 1, "assets": [["id": "apple", "name": "old"], ["id": "other-app"], ["id": "lumen"]], "categories": [["id": "other-category"]]]
        let result = LockScreenVideoManager.rebasingManifest(apple: current, previousApple: old, custom: custom)
        let assets = result["assets"] as? [[String: String]] ?? []
        #expect(result["version"] as? Int == 2)
        #expect(assets.first { $0["id"] == "apple" }?["name"] == "new")
        #expect(Set(assets.compactMap { $0["id"] }) == ["apple", "new-apple", "other-app", "lumen"])
        #expect((result["categories"] as? [[String: String]])?.first?["id"] == "other-category")
    }

    @Test func displayTargetingKeepsOtherScreensAndSelectsLinkedContent() throws {
        let original: [String: Any] = ["Type": "linked", "Linked": try section("apple")]
        let root: [String: Any] = ["SystemDefault": original, "AllSpacesAndDisplays": original,
            "Displays": ["internal": original, "external": original],
            "Spaces": ["space": ["Default": original, "Displays": ["external": original]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: ["assetID": "lumen"], format: .binary, options: 0)
        let updated = try LockScreenVideoManager.selectingWallpaper(in: root, configuration: data,
            desktopOptions: Data(), idleOptions: Data(), targetDisplayIDs: ["internal"], allDisplays: false)
        #expect(LockScreenVideoManager.wallpaperSelectionMatches("lumen", in: updated, targetDisplayIDs: ["internal"], allDisplays: false))
        #expect(!LockScreenVideoManager.wallpaperSelectionMatches("lumen", in: updated, targetDisplayIDs: ["external"], allDisplays: false))
        let display = (updated as? [String: Any])?["Displays"] as? [String: [String: Any]]
        #expect(display?["external"]?["Type"] as? String == "linked")
        #expect(display?["internal"]?["Type"] as? String == "individual")
        #expect(LockScreenVideoManager.wallpaperSelectionMatches("lumen", in: display?["internal"]?["Linked"] ?? [:]) == false)
        #expect((updated as? [String: Any])?["AllSpacesAndDisplays"] == nil)
        let restored = try LockScreenVideoManager.restoringWallpaperSections(in: updated, from: root, assetID: "lumen")
        #expect(((restored as? [String: Any])?["AllSpacesAndDisplays"] as? [String: Any])?["Type"] as? String == "linked")
        let restoredDisplays = (restored as? [String: Any])?["Displays"] as? [String: [String: Any]]
        #expect(restoredDisplays?["internal"]?["Type"] as? String == "linked")
        #expect(restoredDisplays?["internal"]?["Desktop"] == nil)
    }

    @Test func reselectsVideoAfterMacOSNormalizesSavedSelections() throws {
        let apple = try section("apple")
        let lumen = try section("lumen")
        let previous: [String: Any] = [
            "SystemDefault": ["Type": "linked", "Linked": apple],
            "AllSpacesAndDisplays": ["Type": "idle", "Idle": apple]
        ]
        let current: [String: Any] = [
            "SystemDefault": ["Type": "individual", "Desktop": lumen, "Idle": lumen],
            "AllSpacesAndDisplays": ["Type": "linked", "Linked": lumen]
        ]
        let restored = try #require(try LockScreenVideoManager.restoringWallpaperSections(
            in: current, from: previous, assetID: "lumen") as? [String: Any])
        #expect(NSDictionary(dictionary: restored).isEqual(to: previous))

        let configuration = try PropertyListSerialization.data(fromPropertyList: ["assetID": "lumen"], format: .binary, options: 0)
        let updated = try LockScreenVideoManager.selectingWallpaper(in: restored, configuration: configuration,
            desktopOptions: Data(), idleOptions: Data(), targetDisplayIDs: ["internal"], allDisplays: true)
        #expect(LockScreenVideoManager.wallpaperSelectionMatches("lumen", in: updated, targetDisplayIDs: ["internal"], allDisplays: true))
    }

    @Test func restorationPreservesUserChangesAndNewSpaces() throws {
        let apple = try section("apple")
        let lumen = try section("lumen")
        let changed = try section("user")
        let defaults: [String: Any] = ["Type": "individual", "Desktop": apple, "Idle": apple]
        let previous: [String: Any] = ["SystemDefault": defaults]
        let current: [String: Any] = ["SystemDefault": ["Type": "individual", "Desktop": changed, "Idle": lumen],
            "Spaces": ["new": ["Default": ["Type": "individual", "Desktop": lumen, "Idle": lumen]]]]
        let restored = try LockScreenVideoManager.restoringWallpaperSections(in: current, from: previous, assetID: "lumen")
        #expect(!LockScreenVideoManager.containsDesktopAsset("lumen", in: restored))
        #expect(LockScreenVideoManager.containsDesktopAsset("user", in: restored))
        #expect(LockScreenVideoManager.containsDesktopAsset("apple", in: restored))
    }

    @Test func allDisplaysCreatesAndRestoresMissingGlobalSelection() throws {
        let original: [String: Any] = ["Type": "individual", "Desktop": try section("apple"), "Idle": try section("apple")]
        let root: [String: Any] = ["SystemDefault": original,
            "Displays": ["internal": original], "Spaces": ["": ["Default": original]]]
        let configuration = try PropertyListSerialization.data(fromPropertyList: ["assetID": "lumen"], format: .binary, options: 0)
        let updated = try LockScreenVideoManager.selectingWallpaper(in: root, configuration: configuration,
            desktopOptions: Data(), idleOptions: Data(), targetDisplayIDs: ["internal"], allDisplays: true)
        let global = (updated as? [String: Any])?["AllSpacesAndDisplays"] as? [String: Any]
        #expect(global?["Type"] as? String == "linked")
        #expect(global?["Desktop"] != nil)
        #expect(global?["Idle"] != nil)
        #expect(LockScreenVideoManager.wallpaperSelectionMatches("lumen", in: global ?? [:]))
        #expect(LockScreenVideoManager.wallpaperSelectionMatches("lumen", in: updated, targetDisplayIDs: ["internal"], allDisplays: true))
        let restored = try LockScreenVideoManager.restoringWallpaperSections(in: updated, from: root, assetID: "lumen")
        #expect((restored as? [String: Any])?["AllSpacesAndDisplays"] == nil)
        #expect(!LockScreenVideoManager.containsDesktopAsset("lumen", in: restored))
        #expect(LockScreenVideoManager.containsDesktopAsset("apple", in: restored))
    }

    @Test func restoringOneScreenPreservesChangesOnAnother() throws {
        let original: [String: Any] = ["Type": "individual", "Desktop": try section("apple"), "Idle": try section("apple")]
        let root: [String: Any] = ["SystemDefault": original,
            "AllSpacesAndDisplays": ["Type": "linked", "Linked": try section("apple")],
            "Displays": ["internal": original, "external": original]]
        let data = try PropertyListSerialization.data(fromPropertyList: ["assetID": "lumen"], format: .binary, options: 0)
        var current = try #require(try LockScreenVideoManager.selectingWallpaper(in: root, configuration: data,
            desktopOptions: Data(), idleOptions: Data(), targetDisplayIDs: ["internal"], allDisplays: false) as? [String: Any])
        var displays = try #require(current["Displays"] as? [String: [String: Any]])
        displays["external"]?["Desktop"] = try section("user")
        current["Displays"] = displays
        let restored = try LockScreenVideoManager.restoringWallpaperSections(in: current, from: root, assetID: "lumen")
        #expect(LockScreenVideoManager.containsDesktopAsset("user", in: restored))
        #expect(!LockScreenVideoManager.containsDesktopAsset("lumen", in: restored))
        #expect((restored as? [String: Any])?["AllSpacesAndDisplays"] == nil)
    }

    @Test func corruptLibraryIsNeverOverwritten() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("library.json")
        #expect(try WallpaperLibrary.load(from: url).isEmpty)
        let corrupt = Data("invalid json".utf8)
        try corrupt.write(to: url)
        #expect(throws: (any Error).self) { try WallpaperLibrary.save([], to: url) }
        #expect(try Data(contentsOf: url) == corrupt)
    }

    @Test func videoPosterCacheSeparatesFilesAndInvalidatesEdits() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        try Data([1]).write(to: source)
        let first = VideoPosterCache.posterURL(for: source, in: root)
        try Data([1, 2]).write(to: source)
        #expect(VideoPosterCache.posterURL(for: source, in: root) != first)
        #expect(VideoPosterCache.posterURL(for: root.appendingPathComponent("other.mov"), in: root) != first)
    }

    @Test func temporalMetadataParserRejectsVideoPayloadAndTruncatedAtoms() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("video.mov")
        func atom(_ type: String, _ payload: Data) -> Data {
            var size = UInt32(payload.count + 8).bigEndian
            return withUnsafeBytes(of: &size) { Data($0) } + Data(type.utf8) + payload
        }
        let groups = atom("sgpd", Data(repeating: 0, count: 4) + Data("tscl".utf8))
            + atom("sgpd", Data(repeating: 0, count: 4) + Data("tsas".utf8))
        try atom("mdat", groups).write(to: url)
        #expect(try !AerialVideoPreparation.hasTemporalMetadata(at: url))
        try atom("moov", atom("trak", atom("mdia", atom("minf", atom("stbl", groups))))).write(to: url)
        #expect(try AerialVideoPreparation.hasTemporalMetadata(at: url))
        try Data([0, 0, 0, 100, 109, 111, 111, 118]).write(to: url)
        #expect(throws: CocoaError.self) { try AerialVideoPreparation.hasTemporalMetadata(at: url) }
    }

    @Test func videoConversionPreservesDurationAndOrientation() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mp4")
        let writer = try AVAssetWriter(outputURL: source, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64, AVVideoHeightKey: 48])
        let transform = CGAffineTransform(rotationAngle: .pi / 2)
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<24 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var pixel: CVPixelBuffer?
            #expect(CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &pixel) == kCVReturnSuccess)
            let buffer = try #require(pixel)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(frame * 10), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 12)))
        }
        writer.endSession(atSourceTime: CMTime(seconds: 2, preferredTimescale: 12))
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        let output = try await AerialVideoPreparation.prepare(source: source)
        defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let actualTransform = try await track.load(.preferredTransform)
        #expect(abs(duration.seconds - 2) < 0.1)
        #expect(abs(actualTransform.b - transform.b) < 0.001)
        #expect(try AerialVideoPreparation.hasTemporalMetadata(at: output))
        let copied = try await AerialVideoPreparation.prepare(source: output)
        defer { try? FileManager.default.removeItem(at: copied.deletingLastPathComponent()) }
        #expect(try Data(contentsOf: copied) == Data(contentsOf: output))
        let coordinator = VideoSurface.Coordinator(url: output, reducedQuality: false)
        #expect(!coordinator.player.preventsDisplaySleepDuringVideoPlayback)
        for _ in 0..<100 where coordinator.player.currentItem == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let item = try #require(coordinator.player.currentItem)
        coordinator.update(url: output, isPlaying: false, reducedQuality: true, playbackSpeed: 1.5)
        #expect(coordinator.player.currentItem === item)
        #expect(item.preferredMaximumResolution == CGSize(width: 1280, height: 720))
        #expect(item.preferredForwardBufferDuration == 2.0)
        coordinator.update(url: output, isPlaying: false, reducedQuality: false, playbackSpeed: 1.0)
        #expect(coordinator.player.currentItem === item)
        #expect(item.preferredMaximumResolution == .zero)
    }

    @Test func wallpaperEngineScannerParsesWorkshopVideosAndSkipsScenes() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }

        let videoDir = root.appendingPathComponent("1001", isDirectory: true)
        let sceneDir = root.appendingPathComponent("1002", isDirectory: true)
        let missingDir = root.appendingPathComponent("1003", isDirectory: true)
        let traversalDir = root.appendingPathComponent("1004", isDirectory: true)
        for dir in [videoDir, sceneDir, missingDir, traversalDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let clipURL = videoDir.appendingPathComponent("loop.mp4")
        try Data([0, 1, 2]).write(to: clipURL)
        try Data(#"{"title":"Neon City","type":"video","file":"loop.mp4","tags":["Cyberpunk","Anime"]}"#.utf8)
            .write(to: videoDir.appendingPathComponent("project.json"))
        try Data(#"{"title":"DirectX Scene","type":"scene","file":"scene.json"}"#.utf8)
            .write(to: sceneDir.appendingPathComponent("project.json"))
        try Data(#"{"title":"Missing Video","type":"video","file":"gone.mp4"}"#.utf8)
            .write(to: missingDir.appendingPathComponent("project.json"))
        try Data(#"{"title":"Escape","type":"video","file":"../1001/loop.mp4"}"#.utf8)
            .write(to: traversalDir.appendingPathComponent("project.json"))

        let scan = WallpaperEngineImporter.scan(directory: root)
        #expect(scan.videos.count == 1)
        #expect(scan.videos.first?.title == "Neon City")
        #expect(scan.videos.first?.tags == ["Cyberpunk", "Anime"])
        #expect(scan.videos.first?.fileURL.standardizedFileURL == clipURL.standardizedFileURL)
        #expect(scan.skippedByType["scene"] == 1)
        #expect(Set(scan.missingFiles) == ["Missing Video", "Escape"])
        #expect(scan.summaryNotice?.contains("1 scene") == true)

        let shadersDir = sceneDir.appendingPathComponent("shaders", isDirectory: true)
        try FileManager.default.createDirectory(at: shadersDir, withIntermediateDirectories: true)
        let childScan = WallpaperEngineImporter.scan(directory: shadersDir)
        #expect(childScan.videos.isEmpty)
        #expect(childScan.skippedByType["scene"] == 1)
        #expect(childScan.summaryNotice?.contains("DirectX Scene") == true)
        #expect(childScan.summaryNotice?.contains("scene.pkg") == true)
    }

    @Test func imageThumbnailCacheDownsamplesLargeImages() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("large.png")
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil,
            width: 1600,
            height: 900,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.1, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        let cgImage = try #require(context.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))

        let thumb = try #require(ImageThumbnailCache.decodeThumbnail(at: url, maxPixelSize: 440))
        #expect(max(thumb.width, thumb.height) <= 440)
    }

    @Test func agentConfigurationDecodesLegacyJSONWithDefaults() throws {
        let legacyJSON = """
        {
            "wallpaper": {
                "id": "00000000-0000-0000-0000-000000000001",
                "title": "Cloudline",
                "subtitle": "Soft sky",
                "symbol": "cloud.sun.fill",
                "colors": ["2563EB"],
                "category": "Sky",
                "kind": "procedural"
            },
            "display": "All Displays",
            "isPlaying": true,
            "reduceQualityOnBattery": true,
            "pauseOnFullscreen": true,
            "pauseOnHighCPU": true,
            "retinaRendering": true,
            "sessionID": "session-1"
        }
        """
        let decoded = try JSONDecoder().decode(WallpaperAgentConfiguration.self, from: Data(legacyJSON.utf8))
        #expect(decoded.playbackSpeed == 1.0)
        #expect(decoded.videoScaleMode == .fill)
        #expect(decoded.canAnimate)
    }
}
