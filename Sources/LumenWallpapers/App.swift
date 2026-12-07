import SwiftUI
import AppKit

@MainActor
final class LumenApplicationDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = WallpaperModel()
    private var mainWindow: NSWindow?
    private var terminationPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.startDesktopWallpaper()
    }

    func showMainWindow(tab: String? = nil) {
        if let tab { model.activeTab = tab }
        NSApp.setActivationPolicy(.regular)
        NSApp.unhide(nil)
        let window: NSWindow
        if let mainWindow {
            window = mainWindow
        } else {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            window.title = "Lumen"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.contentMinSize = NSSize(width: 1080, height: 720)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.delegate = self
            window.contentViewController = NSHostingController(rootView: MainWindowRoot(model: model)
                .frame(minWidth: 1080, minHeight: 720)
                .preferredColorScheme(.dark))
            if !window.setFrameUsingName("LumenMain") { window.center() }
            window.setFrameAutosaveName("LumenMain")
            mainWindow = window
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        mainWindow = nil
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        Task {
            let shouldQuit = await model.handoffWallpaperOnQuit()
            terminationPending = false
            if !shouldQuit { showMainWindow() }
            sender.reply(toApplicationShouldTerminate: shouldQuit)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        showMainWindow()
        return false
    }
}

@main
struct LumenWallpapersApp: App {
    @NSApplicationDelegateAdaptor(LumenApplicationDelegate.self) private var applicationDelegate

    var body: some Scene {
        MenuBarExtra("Lumen", systemImage: "sparkles") {
            LumenMenu(model: applicationDelegate.model, applicationDelegate: applicationDelegate)
        }
    }
}

private struct LumenMenu: View {
    @ObservedObject var model: WallpaperModel
    let applicationDelegate: LumenApplicationDelegate

    var body: some View {
        Button(model.isPlaying ? "Pause Wallpaper" : "Resume Wallpaper") { model.isPlaying.toggle() }
        Button("Settings") { applicationDelegate.showMainWindow(tab: "Settings") }
        Divider()
        Button("Open Lumen") { applicationDelegate.showMainWindow() }
        Button("Quit") { NSApp.terminate(nil) }
    }
}

private struct MainWindowRoot: View {
    @ObservedObject var model: WallpaperModel
    @StateObject private var updates = ReleaseUpdateChecker()

    var body: some View {
        DashboardView(model: model)
            .task { await updates.checkIfNeeded() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await updates.checkIfNeeded() }
            }
            .sheet(item: $updates.availableRelease) { release in
                VStack(alignment: .leading, spacing: 18) {
                    Label("Lumen \(release.tag_name) is available", systemImage: "arrow.down.circle.fill")
                        .font(.title2.weight(.semibold))
                    Text("A new version is ready on GitHub. View the release notes and download the latest app.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Dismiss") { updates.availableRelease = nil }
                            .keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("View Release") {
                            NSWorkspace.shared.open(release.url)
                            updates.availableRelease = nil
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(28)
                .frame(width: 430)
                .onAppear { updates.markPresented(release) }
            }
    }
}
