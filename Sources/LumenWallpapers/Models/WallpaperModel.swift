import SwiftUI
import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum DiscoverSource: String, CaseIterable, Identifiable {
    case wallhaven = "Images"
    case nasa = "NASA 4K"
    case pixabay = "Pixabay"
    case pexels = "Pexels"

    var id: String { rawValue }
}

@MainActor
final class WallpaperModel: NSObject, ObservableObject {
    private static let selectedWallpaperDefaultsKey = "selectedWallpaperPersistenceKey"
    private static let isPlayingDefaultsKey = "isPlaying"
    private static let selectedDisplayDefaultsKey = "selectedDisplay"
    private static let reduceQualityOnBatteryDefaultsKey = "reduceQualityOnBattery"
    private static let pauseOnFullscreenDefaultsKey = "pauseOnFullscreen"
    private static let pauseOnHighCPUDefaultsKey = "pauseOnHighCPU"
    private static let retinaRenderingDefaultsKey = "retinaRendering"
    private static let keepAnimatingAfterQuitDefaultsKey = "keepAnimatingAfterQuit"
    private static let lockScreenVideoEnabledDefaultsKey = "lockScreenVideoEnabled"
    private static let playbackSpeedDefaultsKey = "videoPlaybackSpeed"
    private static let videoScaleModeDefaultsKey = "videoScaleMode"
    private static let pexelsAPIKeyDefaultsKey = "pexelsAPIKey"
    private static let pixabayAPIKeyDefaultsKey = "pixabayAPIKey"
    private static let wallhavenAPIKeyDefaultsKey = "wallhavenAPIKey"
    private static let allowNSFWSearchDefaultsKey = "allowNSFWSearch"

    @Published var selected: Wallpaper
    @Published var isPlaying: Bool {
        didSet {
            UserDefaults.standard.set(isPlaying, forKey: Self.isPlayingDefaultsKey)
            syncDesktopWallpaper()
        }
    }
    @Published var selectedDisplay: String {
        didSet {
            UserDefaults.standard.set(selectedDisplay, forKey: Self.selectedDisplayDefaultsKey)
            syncDesktopWallpaper()
            updateSystemWallpaper()
        }
    }
    @Published var activeTab = "Home" {
        didSet {
            if activeTab == "Settings", Int(cpuUsage.rounded()) != Int(latestCPUUsage.rounded()) {
                cpuUsage = latestCPUUsage
            }
        }
    }
    @Published var discoverSource: DiscoverSource = .wallhaven
    @Published var librarySearchDraft = ""
    @Published private var librarySearchQuery = ""
    @Published private(set) var wallpapers: [Wallpaper]
    @Published var importError: String?
    @Published private(set) var pendingWallpaper: Wallpaper?
    var previewWallpaper: Wallpaper { pendingWallpaper ?? selected }
    @Published var launchAtLoginEnabled = false
    @Published private(set) var lockScreenVideoEnabled: Bool
    @Published var reduceQualityOnBattery: Bool {
        didSet {
            UserDefaults.standard.set(reduceQualityOnBattery, forKey: Self.reduceQualityOnBatteryDefaultsKey)
            syncDesktopWallpaper()
        }
    }
    @Published var pauseOnFullscreen: Bool {
        didSet {
            UserDefaults.standard.set(pauseOnFullscreen, forKey: Self.pauseOnFullscreenDefaultsKey)
            syncDesktopWallpaper()
        }
    }
    @Published var pauseOnHighCPU: Bool {
        didSet {
            UserDefaults.standard.set(pauseOnHighCPU, forKey: Self.pauseOnHighCPUDefaultsKey)
            syncDesktopWallpaper()
        }
    }
    @Published var retinaRendering: Bool {
        didSet {
            UserDefaults.standard.set(retinaRendering, forKey: Self.retinaRenderingDefaultsKey)
            syncDesktopWallpaper()
        }
    }
    @Published var playbackSpeed: Double {
        didSet {
            let clamped = max(0.5, min(2.0, playbackSpeed))
            if clamped != playbackSpeed {
                playbackSpeed = clamped
                return
            }
            UserDefaults.standard.set(playbackSpeed, forKey: Self.playbackSpeedDefaultsKey)
            syncDesktopWallpaper()
        }
    }
    @Published var videoScaleMode: VideoScaleMode {
        didSet {
            UserDefaults.standard.set(videoScaleMode.rawValue, forKey: Self.videoScaleModeDefaultsKey)
            syncDesktopWallpaper()
        }
    }
    @Published var keepAnimatingAfterQuit: Bool {
        didSet {
            UserDefaults.standard.set(keepAnimatingAfterQuit, forKey: Self.keepAnimatingAfterQuitDefaultsKey)
        }
    }
    @Published var isMainWindowVisible = false
    @Published private(set) var isOnBattery = false
    @Published private(set) var isFullscreenAppActive = false
    @Published private(set) var isHighCPUUsage = false
    @Published private(set) var cpuUsage = 0.0
    @Published private(set) var isSystemSleeping = false
    @Published private(set) var areScreensSleeping = false
    @Published var pexelsAPIKey: String {
        didSet {
            UserDefaults.standard.set(pexelsAPIKey, forKey: Self.pexelsAPIKeyDefaultsKey)
            refreshRecommendations(debounce: true)
        }
    }
    @Published var pixabayAPIKey: String {
        didSet {
            UserDefaults.standard.set(pixabayAPIKey, forKey: Self.pixabayAPIKeyDefaultsKey)
            refreshRecommendations(debounce: true)
        }
    }
    @Published var wallhavenAPIKey: String {
        didSet {
            UserDefaults.standard.set(wallhavenAPIKey, forKey: Self.wallhavenAPIKeyDefaultsKey)
            refreshRecommendations(debounce: true)
        }
    }
    @Published var allowNSFWSearch: Bool {
        didSet {
            UserDefaults.standard.set(allowNSFWSearch, forKey: Self.allowNSFWSearchDefaultsKey)
            recommendations.removeAll()
            refreshRecommendations()
        }
    }
    @Published private(set) var recommendations: [DiscoverRecommendation] = []
    @Published private(set) var activeDownloadKeys = Set<String>()

    let wallhavenBrowse = WallhavenBrowseModel()
    let nasaBrowse = NASABrowseModel()
    let pixabayBrowse = PixabayBrowseModel()
    let pexelsBrowse = PexelsBrowseModel()

    private var desktopController: DesktopWallpaperController?
    private let lockScreenVideoManager: LockScreenVideoManager
    private let performanceSampler = SystemPerformanceSampler()
    private var systemTimer: Timer?
    private var systemConditionsTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenConfigurationObserver: NSObjectProtocol?
    private var occludedWallpaperScreens = Set<String>()
    private var recommendationTask: Task<Void, Never>?
    private var latestCPUUsage = 0.0
    private var wallpaperUpdateTask: Task<Void, Never>?
    private var wallpaperRequestID = UUID()
    private var libraryLoadFailed = false

    private let libraryURL: URL
    private let builtIns: [Wallpaper] = [
        .builtIn("Cloudline", "Soft sky / Procedural", "cloud.sun.fill", ["2563EB", "E5E7EB", "22D3EE"], "Sky"),
        .builtIn("Aurora Borealis", "Northern lights / Procedural", "sparkles", ["042F2E", "10B981", "38BDF8", "6366F1"], "Nature"),
        .builtIn("Starfield Drift", "Deep space / Procedural", "moon.stars.fill", ["020617", "1E1B4B", "312E81"], "Space"),
        .builtIn("Neon Horizon", "Synthwave grid / Procedural", "sun.haze.fill", ["1E1B4B", "6366F1", "F43F5E"], "Cyberpunk"),
        .builtIn("Midnight Rain", "Calm storm / Procedural", "cloud.rain.fill", ["0F172A", "1E293B", "38BDF8"], "Ambient"),
        .builtIn("Liquid Obsidian", "Minimal dark / Procedural", "drop.fill", ["09090B", "27272A", "52525B"], "Minimal")
    ]

    override init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        libraryURL = base.appendingPathComponent("LumenWallpapers/Library", isDirectory: true)
        lockScreenVideoManager = LockScreenVideoManager()
        lockScreenVideoEnabled = Self.storedBool(forKey: Self.lockScreenVideoEnabledDefaultsKey, defaultValue: true)
        wallpapers = []
        isPlaying = Self.storedBool(forKey: Self.isPlayingDefaultsKey, defaultValue: true)
        selectedDisplay = UserDefaults.standard.string(forKey: Self.selectedDisplayDefaultsKey) ?? "Built-in Display"
        reduceQualityOnBattery = Self.storedBool(forKey: Self.reduceQualityOnBatteryDefaultsKey, defaultValue: true)
        pauseOnFullscreen = Self.storedBool(forKey: Self.pauseOnFullscreenDefaultsKey, defaultValue: true)
        pauseOnHighCPU = Self.storedBool(forKey: Self.pauseOnHighCPUDefaultsKey, defaultValue: true)
        retinaRendering = Self.storedBool(forKey: Self.retinaRenderingDefaultsKey, defaultValue: true)
        let savedSpeed = UserDefaults.standard.object(forKey: Self.playbackSpeedDefaultsKey) as? Double ?? 1.0
        playbackSpeed = max(0.5, min(2.0, savedSpeed))
        videoScaleMode = UserDefaults.standard.string(forKey: Self.videoScaleModeDefaultsKey)
            .flatMap(VideoScaleMode.init(rawValue:)) ?? .fill
        keepAnimatingAfterQuit = Self.storedBool(forKey: Self.keepAnimatingAfterQuitDefaultsKey, defaultValue: true)
        pexelsAPIKey = UserDefaults.standard.string(forKey: Self.pexelsAPIKeyDefaultsKey) ?? ""
        pixabayAPIKey = UserDefaults.standard.string(forKey: Self.pixabayAPIKeyDefaultsKey) ?? ""
        wallhavenAPIKey = UserDefaults.standard.string(forKey: Self.wallhavenAPIKeyDefaultsKey) ?? ""
        allowNSFWSearch = Self.storedBool(forKey: Self.allowNSFWSearchDefaultsKey, defaultValue: false)
        try? FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
        LegacyWallpaperMigration.cleanupOldSnapshotState(directory: libraryURL)
        let stored: [Wallpaper]
        var libraryError: String?
        do { stored = try WallpaperLibrary.load(from: libraryURL.appendingPathComponent("library.json")) }
        catch {
            stored = []
            libraryLoadFailed = true
            libraryError = "Could not read library.json. The file has been preserved; library changes are disabled until it is repaired."
        }
        let availableWallpapers = builtIns + stored
        wallpapers = availableWallpapers
        let savedKey = UserDefaults.standard.string(forKey: Self.selectedWallpaperDefaultsKey)
        selected = availableWallpapers.first { $0.persistenceKey == savedKey } ?? availableWallpapers[0]
        super.init()
        importError = libraryError
        do { try agentConfiguration().save() }
        catch { importError = "Could not reset background wallpaper: \(error.localizedDescription)" }
        launchAtLoginEnabled = LaunchAtLoginManager.isEnabled
        startSystemMonitoring()
    }

    var builtInWallpapers: [Wallpaper] {
        wallpapers.filter { $0.kind == .procedural }
    }

    var effectiveIsPlaying: Bool {
        isPlaying
            && !isSystemSleeping
            && !areScreensSleeping
            && !(pauseOnFullscreen && isFullscreenAppActive)
            && !(pauseOnHighCPU && isHighCPUUsage)
    }

    var isReducedQualityActive: Bool {
        reduceQualityOnBattery && isOnBattery
    }

    var pauseReason: String? {
        if !isPlaying { return "Paused manually" }
        if isSystemSleeping || areScreensSleeping { return "Paused while the Mac is sleeping" }
        if pauseOnFullscreen && isFullscreenAppActive { return "Paused for a full-screen app" }
        if pauseOnHighCPU && isHighCPUUsage { return "Paused because CPU usage is high" }
        return nil
    }

    private static func storedBool(forKey key: String, defaultValue: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }

    private func startSystemMonitoring() {
        let notificationCenter = NSWorkspace.shared.notificationCenter
        let pauseNotifications: [(Notification.Name, Bool)] = [
            (NSWorkspace.willSleepNotification, true),
            (NSWorkspace.screensDidSleepNotification, true),
            (NSWorkspace.didWakeNotification, false),
            (NSWorkspace.screensDidWakeNotification, false)
        ]
        for (name, sleeping) in pauseNotifications {
            let observer = notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if sleeping {
                        if name == NSWorkspace.screensDidSleepNotification {
                            self.areScreensSleeping = true
                        } else {
                            self.isSystemSleeping = true
                        }
                    } else {
                        if name == NSWorkspace.screensDidWakeNotification {
                            self.areScreensSleeping = false
                        } else {
                            self.isSystemSleeping = false
                        }
                    }
                    self.syncDesktopWallpaper()
                }
            }
            workspaceObservers.append(observer)
        }

        let timer = Timer(timeInterval: 1.5, target: self, selector: #selector(systemTimerFired), userInfo: nil, repeats: true)
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        systemTimer = timer
        updateSystemConditions()
    }

    @objc private func systemTimerFired() {
        if isSystemSleeping || areScreensSleeping { return }
        if previewWallpaper.kind == .image && (!isMainWindowVisible || activeTab != "Settings") { return }
        updateSystemConditions()
    }

    private func updateSystemConditions() {
        systemConditionsTask?.cancel()
        let sampler = performanceSampler
        systemConditionsTask = Task { @MainActor [weak self] in
            let sample = await Task.detached(priority: .utility) {
                await sampler.sample()
            }.value
            guard !Task.isCancelled else { return }
            self?.applySystemConditions(sample)
        }
    }

    private func applySystemConditions(_ sample: SystemPerformanceSample) {
        let wasPlaying = effectiveIsPlaying
        let wasReducedQuality = isReducedQualityActive
        if isOnBattery != sample.isOnBattery {
            isOnBattery = sample.isOnBattery
        }
        if let cpuUsage = sample.cpuUsage {
            latestCPUUsage = cpuUsage
            if activeTab == "Settings", Int(self.cpuUsage.rounded()) != Int(cpuUsage.rounded()) {
                self.cpuUsage = cpuUsage
            }
        }
        if isHighCPUUsage != sample.isHighCPUUsage {
            isHighCPUUsage = sample.isHighCPUUsage
        }
        if effectiveIsPlaying != wasPlaying || isReducedQualityActive != wasReducedQuality {
            syncDesktopWallpaper()
        }
    }

    func runLibrarySearch() { librarySearchQuery = librarySearchDraft }

    var libraryWallpapers: [Wallpaper] { Self.filterLibrary(wallpapers, query: librarySearchQuery) }

    static func filterLibrary(_ wallpapers: [Wallpaper], query: String) -> [Wallpaper] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return wallpapers.filter {
            $0.kind != .procedural && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                || $0.category.localizedCaseInsensitiveContains(query))
        }
    }

    func wallpaperForWallhaven(_ item: WallhavenWallpaper) -> Wallpaper? {
        wallpapers.first {
            $0.attributionURL == item.url
                || $0.sourceURL?.contains("wallhaven-\(item.id)") == true
                || $0.title == "Wallhaven \(item.id)"
        }
    }

    func wallpaperForPexels(_ item: PexelsVideo) -> Wallpaper? {
        wallpapers.first {
            $0.attributionURL == item.url
                || $0.sourceURL?.contains("pexels-\(item.id)") == true
                || $0.title == "Pexels \(item.id)"
        }
    }

    func wallpaperForPixabay(_ item: PixabayVideo) -> Wallpaper? {
        wallpapers.first {
            $0.attributionURL == item.pageURL
                || $0.sourceURL?.contains("pixabay-\(item.id)") == true
        }
    }

    func wallpaperForNASA(_ item: NASAVideo) -> Wallpaper? {
        wallpapers.first {
            $0.attributionURL == item.detailPageURL.absoluteString
                || $0.sourceURL?.contains("nasa-\(item.id)") == true
        }
    }

    func isDownloading(key: String) -> Bool {
        activeDownloadKeys.contains(key)
    }

    func refreshRecommendations(debounce: Bool = false) {
        recommendationTask?.cancel()
        let pexelsKey = pexelsAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let pixabayKey = pixabayAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let wallhavenKey = wallhavenAPIKey
        let includeNSFW = allowNSFWSearch
        recommendationTask = Task { @MainActor [weak self] in
            if debounce {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }

            async let wallhavenResult = try? WallhavenAPI.search(
                query: "",
                page: 1,
                sorting: "random",
                includeNSFW: includeNSFW,
                apiKey: wallhavenKey
            )
            async let nasaResult = try? NASAVideoAPI.search(query: NASAVideoAPI.defaultQuery, page: 1)
            async let pixabayResult: (items: [PixabayVideo], hasMore: Bool)? = pixabayKey.isEmpty
                ? nil
                : (try? await PixabayAPI.search(query: "", page: 1, apiKey: pixabayKey))
            async let pexelsResult: (items: [PexelsVideo], hasMore: Bool)? = pexelsKey.isEmpty
                ? nil
                : (try? await PexelsAPI.search(query: "wallpaper", page: 1, apiKey: pexelsKey))

            var items: [DiscoverRecommendation] = []
            if let imageResult = await wallhavenResult {
                items.append(contentsOf: imageResult.items.shuffled().prefix(3).map(DiscoverRecommendation.image))
            }
            if let nasa = await nasaResult {
                items.append(contentsOf: nasa.items.shuffled().prefix(3).map(DiscoverRecommendation.nasa))
            }
            if let pixabay = await pixabayResult {
                items.append(contentsOf: pixabay.items.shuffled().prefix(3).map(DiscoverRecommendation.pixabay))
            }
            if let pexels = await pexelsResult {
                items.append(contentsOf: pexels.items.shuffled().prefix(3).map(DiscoverRecommendation.pexels))
            }
            guard !Task.isCancelled else { return }
            self?.recommendations = items.shuffled()
        }
    }

    func startDesktopWallpaper() {
        guard desktopController == nil else { return }
        let controller = DesktopWallpaperController()
        controller.onOcclusionChange = { [weak self] screenKey, isVisible in
            Task { @MainActor [weak self] in
                self?.updateWallpaperOcclusion(screenKey: screenKey, isVisible: isVisible)
            }
        }
        desktopController = controller
        screenConfigurationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncDesktopWallpaper()
                self?.updateSystemWallpaper()
            }
        }
        syncDesktopWallpaper()
        updateSystemWallpaper()
    }

    private func synchronizeSystemWallpaper(_ wallpaper: Wallpaper, videoEnabled: Bool? = nil) async throws -> String? {
        try Task.checkCancellation()
        let display = selectedDisplay
        if videoEnabled ?? lockScreenVideoEnabled, wallpaper.kind == .video {
            guard let url = wallpaper.url else { throw LockScreenVideoError.videoMissing }
            return try await Self.applyNativeVideo {
                try await lockScreenVideoManager.installAndConfigure(videoURL: url, display: display)
            } validateSource: {
                try await AerialVideoPreparation.validateSource(url)
            }
        }
        let imageURL = try await PersistentWallpaperManager.prepare(wallpaper: wallpaper)
        if lockScreenVideoManager.hasStoredConfiguration {
            try lockScreenVideoManager.restorePreviousWallpaper()
        }
        try Task.checkCancellation()
        try PersistentWallpaperManager.apply(imageURL: imageURL, display: display)
        return nil
    }

    static func applyNativeVideo(install: () async throws -> Void, validateSource: () async throws -> Void) async throws -> String? {
        do {
            try await install()
            return nil
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? LockScreenVideoError) == .displayMissing { throw error }
            try await validateSource()
            try Task.checkCancellation()
            return "Playing on the desktop only. \(error.localizedDescription)"
        }
    }

    private func beginWallpaperUpdate() -> UUID {
        wallpaperUpdateTask?.cancel()
        lockScreenVideoManager.cancelPendingInstallation()
        wallpaperRequestID = UUID()
        pendingWallpaper = nil
        return wallpaperRequestID
    }

    private func finishWallpaperUpdate(_ id: UUID) {
        if wallpaperRequestID == id {
            pendingWallpaper = nil
            syncDesktopWallpaper()
        }
    }

    private func updateSystemWallpaper() {
        let id = beginWallpaperUpdate()
        let wallpaper = selected
        wallpaperUpdateTask = Task {
            defer { finishWallpaperUpdate(id) }
            do {
                try Task.checkCancellation()
                guard wallpaperRequestID == id else { return }
                if let warning = try await synchronizeSystemWallpaper(wallpaper), wallpaperRequestID == id {
                    importError = warning
                }
            }
            catch {
                if !(error is CancellationError), wallpaperRequestID == id {
                    importError = "Could not update the macOS wallpaper: \(error.localizedDescription)"
                }
            }
        }
    }

    private func updateWallpaperOcclusion(screenKey: String, isVisible: Bool) {
        let wasPlaying = effectiveIsPlaying
        if isVisible {
            occludedWallpaperScreens.remove(screenKey)
        } else {
            occludedWallpaperScreens.insert(screenKey)
        }
        let fullscreenIsActive = !occludedWallpaperScreens.isEmpty
        if isFullscreenAppActive != fullscreenIsActive {
            isFullscreenAppActive = fullscreenIsActive
        }
        if effectiveIsPlaying != wasPlaying {
            syncDesktopWallpaper()
        }
    }

    func syncDesktopWallpaper() {
        desktopController?.apply(
            wallpaper: previewWallpaper,
            isPlaying: effectiveIsPlaying,
            display: selectedDisplay,
            reducedQuality: isReducedQualityActive,
            retinaRendering: retinaRendering,
            playbackSpeed: playbackSpeed,
            videoScaleMode: videoScaleMode,
            isSuspended: isSystemSleeping || areScreensSleeping
        )
    }

    private func agentConfiguration(sessionID: String? = nil) -> WallpaperAgentConfiguration {
        WallpaperAgentConfiguration(
            wallpaper: selected,
            display: selectedDisplay,
            isPlaying: sessionID != nil && isPlaying,
            reduceQualityOnBattery: reduceQualityOnBattery,
            pauseOnFullscreen: pauseOnFullscreen,
            pauseOnHighCPU: pauseOnHighCPU,
            retinaRendering: retinaRendering,
            playbackSpeed: playbackSpeed,
            videoScaleMode: videoScaleMode,
            sessionID: sessionID
        )
    }

    func handoffWallpaperOnQuit() async -> Bool {
        let id = beginWallpaperUpdate()
        defer { finishWallpaperUpdate(id) }
        do {
            try agentConfiguration().save()
            let warning = try await synchronizeSystemWallpaper(selected)
            try Task.checkCancellation()
            guard wallpaperRequestID == id else { return false }
            if let warning { NSLog("%@", warning) }
        } catch {
            importError = "Could not keep your wallpaper after quitting: \(error.localizedDescription)"
            return false
        }

        guard keepAnimatingAfterQuit,
              isPlaying,
              selected.kind == .procedural || selected.kind == .video else {
            return true
        }

        let agentURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LumenWallpaperAgent")
        guard FileManager.default.isExecutableFile(atPath: agentURL.path) else {
            NSLog("LumenWallpaperAgent helper not found at %@; quitting without background animation.", agentURL.path)
            return true
        }

        do {
            let sessionID = UUID().uuidString
            try agentConfiguration(sessionID: sessionID).save()
            let agent = Process()
            agent.executableURL = agentURL
            agent.arguments = ["--parent-pid", String(ProcessInfo.processInfo.processIdentifier), "--session", sessionID]
            try agent.run()
        } catch {
            try? agentConfiguration().save()
            importError = "Could not start the background wallpaper: \(error.localizedDescription)"
            return false
        }
        return true
    }

    @discardableResult
    func select(_ wallpaper: Wallpaper) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard wallpapers.contains(where: { $0.id == wallpaper.id }) else { return false }
        let id = beginWallpaperUpdate()
        pendingWallpaper = wallpaper
        syncDesktopWallpaper()
        defer { finishWallpaperUpdate(id) }
        let warning: String?
        do {
            warning = try await synchronizeSystemWallpaper(wallpaper)
            try Task.checkCancellation()
        } catch {
            if !(error is CancellationError), wallpaperRequestID == id {
                importError = "Could not switch wallpaper: \(error.localizedDescription)"
            }
            return false
        }
        guard wallpaperRequestID == id, let current = wallpapers.first(where: { $0.id == wallpaper.id }) else { return false }
        selected = current
        UserDefaults.standard.set(wallpaper.persistenceKey, forKey: Self.selectedWallpaperDefaultsKey)
        syncDesktopWallpaper()
        if let warning { importError = warning }
        do { try agentConfiguration().save() }
        catch { importError = "Could not update background wallpaper: \(error.localizedDescription)" }
        return true
    }

    func configureLockScreenVideo() async {
        guard selected.kind == .video else {
            importError = "Select an imported video before setting up Video Wallpaper."
            return
        }
        await setLockScreenVideo(true)
    }

    func setLockScreenVideo(_ enabled: Bool) async {
        guard !Task.isCancelled else { return }
        let id = beginWallpaperUpdate()
        defer { finishWallpaperUpdate(id) }
        do {
            let warning = try await synchronizeSystemWallpaper(selected, videoEnabled: enabled)
            try Task.checkCancellation()
            guard wallpaperRequestID == id else { return }
            lockScreenVideoEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: Self.lockScreenVideoEnabledDefaultsKey)
            if let warning { importError = warning }
        } catch {
            if !(error is CancellationError), wallpaperRequestID == id {
                importError = "Could not update Video Wallpaper: \(error.localizedDescription)"
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try LaunchAtLoginManager.enable()
            } else {
                try LaunchAtLoginManager.disable()
            }
            launchAtLoginEnabled = LaunchAtLoginManager.isEnabled
        } catch {
            launchAtLoginEnabled = LaunchAtLoginManager.isEnabled
            importError = "Could not update Launch at Login: \(error.localizedDescription)"
        }
    }

    func importWallpaper() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .image, .folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Select video/image files or a Wallpaper Engine folder (containing project.json)."
        guard panel.runModal() == .OK else { return }
        await importURLs(panel.urls)
    }

    func importWallpaperEngineFolder() async {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Import"
        panel.message = "Select a Wallpaper Engine folder (with project.json) or Steam's workshop/content/431960 directory."
        guard panel.runModal() == .OK else { return }
        await importURLs(panel.urls)
    }

    func importURLs(_ urls: [URL]) async {
        var copiedURLs: [URL] = []
        var imported: [Wallpaper] = []
        var notices: [String] = []
        var unsupportedFiles: [String] = []

        do {
            for url in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    let scan = WallpaperEngineImporter.scan(directory: url)
                    if scan.hasAnyProjects {
                        if let summary = scan.summaryNotice {
                            notices.append(summary)
                        }
                        for candidate in scan.videos {
                            guard await isSupportedVideoFile(at: candidate.fileURL) else {
                                unsupportedFiles.append("\(candidate.title) (\(candidate.fileURL.lastPathComponent))")
                                continue
                            }
                            let safeName = safeFileStem(candidate.title)
                            let ext = candidate.fileURL.pathExtension.isEmpty ? "mp4" : candidate.fileURL.pathExtension
                            let destination = uniqueDestination(named: safeName, ext: ext)
                            try FileManager.default.copyItem(at: candidate.fileURL, to: destination)
                            copiedURLs.append(destination)
                            let subtitle = candidate.tags.isEmpty
                                ? "Wallpaper Engine video"
                                : "\(candidate.tags.prefix(2).joined(separator: " · ")) · Wallpaper Engine"
                            imported.append(Wallpaper(
                                id: UUID(),
                                title: candidate.title,
                                subtitle: subtitle,
                                symbol: "play.rectangle.fill",
                                colors: ["334155", "0F172A"],
                                category: candidate.tags.first ?? "Wallpaper Engine",
                                kind: .video,
                                sourceURL: destination.path
                            ))
                        }
                    } else {
                        notices.append("No Wallpaper Engine project.json found in \"\(url.lastPathComponent)\".")
                    }
                    continue
                }

                let kind = detectMediaKind(for: url)
                guard let kind else {
                    unsupportedFiles.append(url.lastPathComponent)
                    continue
                }
                if kind == .video {
                    guard await isSupportedVideoFile(at: url) else {
                        unsupportedFiles.append(url.lastPathComponent)
                        continue
                    }
                } else if !isSupportedImageFile(at: url) {
                    unsupportedFiles.append(url.lastPathComponent)
                    continue
                }

                let safeName = safeFileStem(url.deletingPathExtension().lastPathComponent)
                let destination = uniqueDestination(named: safeName, ext: url.pathExtension)
                try FileManager.default.copyItem(at: url, to: destination)
                copiedURLs.append(destination)
                imported.append(Wallpaper(
                    id: UUID(),
                    title: url.deletingPathExtension().lastPathComponent,
                    subtitle: kind == .video ? "Imported video" : "Imported image",
                    symbol: kind == .video ? "play.rectangle.fill" : "photo.fill",
                    colors: ["334155", "0F172A"],
                    category: "My Library",
                    kind: kind,
                    sourceURL: destination.path
                ))
            }

            if !imported.isEmpty {
                try persistImported(wallpapers + imported)
                wallpapers.append(contentsOf: imported)
                if let first = imported.first { await select(first) }
            }

            if !unsupportedFiles.isEmpty {
                notices.append("Could not import unsupported or unplayable file(s): \(unsupportedFiles.prefix(3).joined(separator: ", "))\(unsupportedFiles.count > 3 ? "…" : ""). Convert WebM/VP9 clips to MP4 or MOV if needed.")
            }
            if !notices.isEmpty {
                importError = notices.joined(separator: "\n")
            }
        } catch {
            copiedURLs.forEach { try? FileManager.default.removeItem(at: $0) }
            importError = "Could not import this file: \(error.localizedDescription)"
        }
    }

    private func detectMediaKind(for url: URL) -> WallpaperKind? {
        let ext = url.pathExtension.lowercased()
        if let utType = UTType(filenameExtension: ext) {
            if utType.conforms(to: .movie) || utType.conforms(to: .video) || utType.conforms(to: .audiovisualContent) {
                return .video
            }
            if utType.conforms(to: .image) {
                return .image
            }
        }
        if ["mov", "mp4", "m4v", "avi"].contains(ext) { return .video }
        if ["jpg", "jpeg", "png", "heic", "webp", "tiff"].contains(ext) { return .image }
        return nil
    }

    private func isSupportedVideoFile(at url: URL) async -> Bool {
        do {
            try await AerialVideoPreparation.validateSource(url)
            return true
        } catch {
            return false
        }
    }

    private func isSupportedImageFile(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    func downloadWallhaven(_ item: WallhavenWallpaper) async -> Bool {
        let key = "wallhaven-\(item.id)"
        if let existing = wallpaperForWallhaven(item) {
            return await select(existing)
        }
        guard !activeDownloadKeys.contains(key) else { return false }
        guard let remoteURL = URL(string: item.path) else {
            importError = "That wallpaper doesn't have a downloadable file."
            return false
        }
        activeDownloadKeys.insert(key)
        defer { activeDownloadKeys.remove(key) }
        do {
            async let pageTitleTask = WebPageMetadata.title(for: item.url, fallback: "")
            let (tempURL, response) = try await URLSession.shared.download(from: remoteURL)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                importError = "Could not download this wallpaper (server error)."
                return false
            }
            if let existing = wallpaperForWallhaven(item) {
                return await select(existing)
            }
            let fallback = WebPageMetadata.suggestedName(
                from: response,
                remoteURL: remoteURL,
                sourceURL: item.source.flatMap(URL.init(string:))
            ) ?? "Wallpaper \(item.id)"
            let fetchedTitle = await pageTitleTask
            let title = fetchedTitle.isEmpty ? fallback : fetchedTitle
            if let existing = wallpaperForWallhaven(item) {
                return await select(existing)
            }
            try Task.checkCancellation()
            let ext = remoteURL.pathExtension.isEmpty ? "jpg" : remoteURL.pathExtension
            let destination = uniqueDestination(named: safeFileStem(title), ext: ext)
            try FileManager.default.moveItem(at: tempURL, to: destination)
            let wallpaper = Wallpaper(
                id: UUID(),
                title: title,
                subtitle: "\(item.resolution) · from Wallhaven",
                symbol: "photo.fill",
                colors: ["334155", "0F172A"],
                category: "Discover",
                kind: .image,
                sourceURL: destination.path,
                attributionURL: item.url
            )
            do {
                try persistImported(wallpapers + [wallpaper])
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            wallpapers.append(wallpaper)
            return await select(wallpaper)
        } catch {
            importError = "Could not download this wallpaper: \(error.localizedDescription)"
            return false
        }
    }

    func downloadPexelsVideo(_ video: PexelsVideo) async -> Bool {
        let key = "pexels-\(video.id)"
        if let existing = wallpaperForPexels(video) {
            return await select(existing)
        }
        guard !activeDownloadKeys.contains(key) else { return false }
        guard let file = video.bestDownloadFile, let remoteURL = URL(string: file.link) else {
            importError = "This Pexels video doesn't have a downloadable file."
            return false
        }
        activeDownloadKeys.insert(key)
        defer { activeDownloadKeys.remove(key) }
        do {
            async let pageTitleTask = WebPageMetadata.title(for: video.url, fallback: "")
            let (tempURL, response) = try await URLSession.shared.download(from: remoteURL)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                importError = "Could not download this video (server error)."
                return false
            }
            if let existing = wallpaperForPexels(video) {
                return await select(existing)
            }
            let fallback = WebPageMetadata.suggestedName(from: response, remoteURL: remoteURL)
                ?? "Pexels Video \(video.id)"
            let fetchedTitle = await pageTitleTask
            let title = fetchedTitle.isEmpty ? fallback : fetchedTitle
            if let existing = wallpaperForPexels(video) {
                return await select(existing)
            }
            try Task.checkCancellation()
            let destination = uniqueDestination(named: safeFileStem(title), ext: "mp4")
            try FileManager.default.moveItem(at: tempURL, to: destination)
            let wallpaper = Wallpaper(
                id: UUID(),
                title: title,
                subtitle: "\(file.width ?? video.width)×\(file.height ?? video.height) · from Pexels",
                symbol: "play.rectangle.fill",
                colors: ["334155", "0F172A"],
                category: "Discover",
                kind: .video,
                sourceURL: destination.path,
                attributionURL: video.url
            )
            do {
                try persistImported(wallpapers + [wallpaper])
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            wallpapers.append(wallpaper)
            return await select(wallpaper)
        } catch {
            importError = "Could not download this video: \(error.localizedDescription)"
            return false
        }
    }

    func downloadPixabayVideo(_ video: PixabayVideo) async -> Bool {
        let key = "pixabay-\(video.id)"
        if let existing = wallpaperForPixabay(video) {
            return await select(existing)
        }
        guard !activeDownloadKeys.contains(key) else { return false }
        guard let file = video.bestDownloadFile, let remoteURL = URL(string: file.url) else {
            importError = "This Pixabay video doesn't have a downloadable file."
            return false
        }
        activeDownloadKeys.insert(key)
        defer { activeDownloadKeys.remove(key) }
        do {
            let (tempURL, response) = try await URLSession.shared.download(from: remoteURL)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                importError = "Could not download this Pixabay video (server error)."
                return false
            }
            if let existing = wallpaperForPixabay(video) {
                return await select(existing)
            }
            try Task.checkCancellation()
            let title = video.displayTitle
            let destination = uniqueDestination(named: safeFileStem("pixabay-\(video.id)-\(title)"), ext: "mp4")
            try FileManager.default.moveItem(at: tempURL, to: destination)
            let wallpaper = Wallpaper(
                id: UUID(),
                title: title,
                subtitle: "\(file.width)×\(file.height) · from Pixabay",
                symbol: "play.rectangle.fill",
                colors: ["334155", "0F172A"],
                category: "Discover",
                kind: .video,
                sourceURL: destination.path,
                attributionURL: video.pageURL
            )
            do {
                try persistImported(wallpapers + [wallpaper])
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            wallpapers.append(wallpaper)
            return await select(wallpaper)
        } catch {
            importError = "Could not download this Pixabay video: \(error.localizedDescription)"
            return false
        }
    }

    func downloadNASAVideo(_ video: NASAVideo) async -> Bool {
        let key = "nasa-\(video.id)"
        if let existing = wallpaperForNASA(video) {
            return await select(existing)
        }
        guard !activeDownloadKeys.contains(key) else { return false }
        activeDownloadKeys.insert(key)
        defer { activeDownloadKeys.remove(key) }
        do {
            let remoteURL = try await NASAVideoAPI.resolveVideoURL(for: video)
            let (tempURL, response) = try await URLSession.shared.download(from: remoteURL)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                importError = "Could not download this NASA video (server error)."
                return false
            }
            if let existing = wallpaperForNASA(video) {
                return await select(existing)
            }
            try Task.checkCancellation()
            let destination = uniqueDestination(named: safeFileStem("nasa-\(video.id)-\(video.title)"), ext: "mp4")
            try FileManager.default.moveItem(at: tempURL, to: destination)
            let wallpaper = Wallpaper(
                id: UUID(),
                title: video.title,
                subtitle: "Space video · from NASA",
                symbol: "play.rectangle.fill",
                colors: ["020617", "1E1B4B"],
                category: "Space",
                kind: .video,
                sourceURL: destination.path,
                attributionURL: video.detailPageURL.absoluteString
            )
            do {
                try persistImported(wallpapers + [wallpaper])
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            wallpapers.append(wallpaper)
            return await select(wallpaper)
        } catch {
            importError = "Could not download this NASA video: \(error.localizedDescription)"
            return false
        }
    }

    func clearCaches() {
        WallpaperImageCache.clear()
        ImageThumbnailCache.shared.clear()
        RemoteImageCache.shared.clear()
        VideoPosterCache.shared.clear()
        PersistentWallpaperManager.pruneOldRevisions(keeping: 1)
    }

    func storageSummary() async -> (libraryBytes: Int64, cacheBytes: Int64) {
        let library = libraryURL
        let posterCache = VideoPosterCache.cacheDirectory
        let persistentPreviews = PersistentWallpaperManager.previewDirectory
        return await Task.detached(priority: .utility) {
            let libSize = Self.directorySize(at: library)
            let cacheSize = Self.directorySize(at: posterCache) + Self.directorySize(at: persistentPreviews)
            return (libSize, cacheSize)
        }.value
    }

    private nonisolated static func directorySize(at url: URL) -> Int64 {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    private func uniqueDestination(named: String, ext: String) -> URL {
        var candidate = libraryURL.appendingPathComponent("\(named).\(ext)")
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) { candidate = libraryURL.appendingPathComponent("\(named) \(index).\(ext)"); index += 1 }
        return candidate
    }

    private func safeFileStem(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:*?\"<>|\\")
        let cleaned = title.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "wallpaper" : String(cleaned.prefix(96))
    }

    private func persistImported(_ items: [Wallpaper]) throws {
        guard !libraryLoadFailed else { throw CocoaError(.fileReadCorruptFile) }
        try WallpaperLibrary.save(items, to: libraryURL.appendingPathComponent("library.json"))
    }

    func remove(_ wallpaper: Wallpaper) async {
        guard wallpaper.kind != .procedural,
              wallpapers.contains(where: { $0.id == wallpaper.id }) else { return }
        if pendingWallpaper?.id == wallpaper.id {
            guard await select(selected) else { return }
        }
        if selected.id == wallpaper.id, let fallback = wallpapers.first(where: { $0.id != wallpaper.id }) {
            guard await select(fallback), selected.id != wallpaper.id else { return }
        }
        let remaining = wallpapers.filter { $0.id != wallpaper.id }
        do {
            try persistImported(remaining)
        } catch {
            importError = "Could not update the library: \(error.localizedDescription)"
            return
        }
        if let url = wallpaper.url {
            do {
                if lockScreenVideoManager.isConfigured(videoURL: url) {
                    try lockScreenVideoManager.restorePreviousWallpaper()
                }
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            } catch {
                try? persistImported(wallpapers)
                importError = "Could not remove this wallpaper: \(error.localizedDescription)"
                return
            }
        }
        wallpapers = remaining
        if selected.id == wallpaper.id, let fallback = wallpapers.first {
            await select(fallback)
        } else {
            syncDesktopWallpaper()
        }
    }

    func rename(_ wallpaper: Wallpaper, to title: String) {
        guard wallpaper.kind != .procedural else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = wallpapers.firstIndex(where: { $0.id == wallpaper.id }) else { return }
        var updated = wallpapers
        updated[index].title = trimmed
        do {
            try persistImported(updated)
        } catch {
            importError = "Could not rename this wallpaper: \(error.localizedDescription)"
            return
        }
        wallpapers = updated
        if selected.id == wallpaper.id {
            selected = wallpapers[index]
        }
    }

}

enum WallpaperLibrary {
    static func load(from url: URL) throws -> [Wallpaper] {
        do { return try JSONDecoder().decode([Wallpaper].self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    static func save(_ items: [Wallpaper], to url: URL) throws {
        // Re-read before saving so externally corrupted libraries are never overwritten.
        _ = try load(from: url)
        let data = try JSONEncoder().encode(items.filter { $0.kind != .procedural })
        try data.write(to: url, options: .atomic)
    }
}
