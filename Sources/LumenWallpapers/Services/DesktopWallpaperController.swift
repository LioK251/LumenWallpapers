import SwiftUI
import AppKit

@MainActor
private final class DesktopWallpaperRenderState: ObservableObject {
    @Published var wallpaper: Wallpaper
    @Published var isPlaying: Bool
    @Published var reducedQuality: Bool
    @Published var playbackSpeed: Double
    @Published var videoScaleMode: VideoScaleMode
    @Published var displayScale: CGFloat

    init(
        wallpaper: Wallpaper,
        isPlaying: Bool,
        reducedQuality: Bool,
        playbackSpeed: Double,
        videoScaleMode: VideoScaleMode,
        displayScale: CGFloat
    ) {
        self.wallpaper = wallpaper
        self.isPlaying = isPlaying
        self.reducedQuality = reducedQuality
        self.playbackSpeed = playbackSpeed
        self.videoScaleMode = videoScaleMode
        self.displayScale = displayScale
    }
}

private struct DesktopWallpaperHostView: View {
    @ObservedObject var state: DesktopWallpaperRenderState

    var body: some View {
        WallpaperMediaView(
            wallpaper: state.wallpaper,
            isPlaying: state.isPlaying,
            reducedQuality: state.reducedQuality,
            playbackSpeed: state.playbackSpeed,
            videoScaleMode: state.videoScaleMode
        )
        .environment(\.displayScale, state.displayScale)
    }
}

@MainActor
final class DesktopWallpaperController {
    static func targetScreens(for display: String) -> [NSScreen] {
        let builtInScreen = NSScreen.screens.first(where: \.isBuiltIn)
        return NSScreen.screens
            .filter { screen in
                display == "All Displays"
                    || (display == "Built-in Display"
                        ? screen == (builtInScreen ?? NSScreen.screens.first)
                        : builtInScreen.map { screen != $0 } ?? true)
            }
            .sorted { $0.persistenceKey < $1.persistenceKey }
    }

    var onOcclusionChange: ((_ screenKey: String, _ isVisible: Bool) -> Void)?

    private struct AppliedSnapshot: Equatable {
        let wallpaper: Wallpaper
        let isPlaying: Bool
        let reducedQuality: Bool
        let retinaRendering: Bool
        let playbackSpeed: Double
        let videoScaleMode: VideoScaleMode
        let isSuspended: Bool
        let screenKeys: [String]
        let screenFrames: [CGRect]
    }

    private var windows: [NSWindow] = []
    private var hostViews: [NSHostingView<DesktopWallpaperHostView>] = []
    private var renderStates: [DesktopWallpaperRenderState] = []
    private var windowScreenKeys: [String] = []
    private var occlusionObservers: [NSObjectProtocol] = []
    private var activeWallpaper: Wallpaper?
    private var activeTargetScreenKeys: [String] = []
    private var lastSnapshot: AppliedSnapshot?

    func apply(
        wallpaper: Wallpaper,
        isPlaying: Bool,
        display: String,
        reducedQuality: Bool,
        retinaRendering: Bool,
        playbackSpeed: Double = 1.0,
        videoScaleMode: VideoScaleMode = .fill,
        isSuspended: Bool
    ) {
        let screens = Self.targetScreens(for: display)
        let targetScreenKeys = screens.map(\.persistenceKey)
        let snapshot = AppliedSnapshot(
            wallpaper: wallpaper,
            isPlaying: isPlaying,
            reducedQuality: reducedQuality,
            retinaRendering: retinaRendering,
            playbackSpeed: playbackSpeed,
            videoScaleMode: videoScaleMode,
            isSuspended: isSuspended,
            screenKeys: targetScreenKeys,
            screenFrames: screens.map(\.frame)
        )
        if snapshot == lastSnapshot && windows.count == screens.count {
            return
        }

        let structureChanged = activeWallpaper != wallpaper || activeTargetScreenKeys != targetScreenKeys

        // Sleep keeps the window and player objects alive; wake-up only changes visibility.
        if isSuspended {
            for index in renderStates.indices {
                let screen = windows[index].screen ?? screens.first ?? NSScreen.screens.first
                let scale = retinaRendering ? (screen?.backingScaleFactor ?? 1) : 1
                updateState(
                    at: index,
                    screen: screen,
                    wallpaper: wallpaper,
                    isPlaying: false,
                    reducedQuality: reducedQuality,
                    playbackSpeed: playbackSpeed,
                    videoScaleMode: videoScaleMode,
                    scale: scale
                )
            }
            removeOcclusionObservers()
            windowScreenKeys.forEach { onOcclusionChange?($0, true) }
            windows.forEach { $0.orderOut(nil) }
            lastSnapshot = snapshot
            return
        }

        if structureChanged || windows.count != screens.count || hostViews.count != screens.count {
            rebuildWindows(
                wallpaper: wallpaper,
                isPlaying: isPlaying,
                reducedQuality: reducedQuality,
                retinaRendering: retinaRendering,
                playbackSpeed: playbackSpeed,
                videoScaleMode: videoScaleMode,
                screens: screens,
                targetScreenKeys: targetScreenKeys
            )
            lastSnapshot = snapshot
            return
        }

        let wasSuspended = lastSnapshot?.isSuspended ?? false
        for (index, screen) in screens.enumerated() {
            let scale = retinaRendering ? screen.backingScaleFactor : 1
            updateState(
                at: index,
                screen: screen,
                wallpaper: wallpaper,
                isPlaying: isPlaying,
                reducedQuality: reducedQuality,
                playbackSpeed: playbackSpeed,
                videoScaleMode: videoScaleMode,
                scale: scale
            )
        }
        installOcclusionObservers()
        if wasSuspended {
            windows.forEach { $0.orderFrontRegardless() }
            for (window, screenKey) in zip(windows, windowScreenKeys) {
                onOcclusionChange?(screenKey, window.occlusionState.contains(.visible))
            }
        }
        lastSnapshot = snapshot
    }

    private func rebuildWindows(
        wallpaper: Wallpaper,
        isPlaying: Bool,
        reducedQuality: Bool,
        retinaRendering: Bool,
        playbackSpeed: Double,
        videoScaleMode: VideoScaleMode,
        screens: [NSScreen],
        targetScreenKeys: [String]
    ) {
        removeOcclusionObservers()
        windowScreenKeys.forEach { onOcclusionChange?($0, true) }
        windowScreenKeys.removeAll()
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        hostViews.removeAll()
        renderStates.removeAll()

        activeWallpaper = wallpaper
        activeTargetScreenKeys = targetScreenKeys

        for screen in screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            let scale = retinaRendering ? screen.backingScaleFactor : 1
            let state = DesktopWallpaperRenderState(
                wallpaper: wallpaper,
                isPlaying: isPlaying,
                reducedQuality: reducedQuality,
                playbackSpeed: playbackSpeed,
                videoScaleMode: videoScaleMode,
                displayScale: scale
            )
            let hostView = NSHostingView(rootView: DesktopWallpaperHostView(state: state))
            hostView.wantsLayer = true
            hostView.layer?.contentsScale = scale
            window.contentView = hostView
            windows.append(window)
            hostViews.append(hostView)
            renderStates.append(state)
            windowScreenKeys.append(screen.persistenceKey)
        }

        installOcclusionObservers()
        windows.forEach { $0.orderFrontRegardless() }
        for (window, screenKey) in zip(windows, windowScreenKeys) {
            onOcclusionChange?(screenKey, window.occlusionState.contains(.visible))
        }
    }

    private func updateState(
        at index: Int,
        screen: NSScreen?,
        wallpaper: Wallpaper,
        isPlaying: Bool,
        reducedQuality: Bool,
        playbackSpeed: Double,
        videoScaleMode: VideoScaleMode,
        scale: CGFloat
    ) {
        if let screen, windows[index].frame != screen.frame {
            windows[index].setFrame(screen.frame, display: true)
        }
        let state = renderStates[index]
        if state.wallpaper != wallpaper { state.wallpaper = wallpaper }
        if state.isPlaying != isPlaying { state.isPlaying = isPlaying }
        if state.reducedQuality != reducedQuality { state.reducedQuality = reducedQuality }
        if state.playbackSpeed != playbackSpeed { state.playbackSpeed = playbackSpeed }
        if state.videoScaleMode != videoScaleMode { state.videoScaleMode = videoScaleMode }
        if state.displayScale != scale { state.displayScale = scale }
        if hostViews[index].layer?.contentsScale != scale {
            hostViews[index].layer?.contentsScale = scale
        }
    }

    private func installOcclusionObservers() {
        guard occlusionObservers.isEmpty else { return }
        for (window, screenKey) in zip(windows, windowScreenKeys) {
            let observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                Task { @MainActor [weak self, weak window] in
                    guard let self, let window else { return }
                    self.onOcclusionChange?(screenKey, window.occlusionState.contains(.visible))
                }
            }
            occlusionObservers.append(observer)
        }
    }

    private func removeOcclusionObservers() {
        let notificationCenter = NotificationCenter.default
        occlusionObservers.forEach(notificationCenter.removeObserver)
        occlusionObservers.removeAll()
    }
}
