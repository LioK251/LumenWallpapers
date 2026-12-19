import SwiftUI
import AppKit

struct PerformanceBar: View {
    @ObservedObject var model: WallpaperModel
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "leaf.fill").foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 3) {
                Text("Optimized for your Mac").font(.system(size: 14, weight: .semibold))
                Text(model.pauseReason ?? (model.isReducedQualityActive ? "Battery mode is reducing wallpaper quality." : "Wallpaper playback is running normally."))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.56))
            }
            Spacer()
            Button {
                model.activeTab = "Settings"
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .buttonStyle(LiquidButtonStyle())
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.12)))
    }
}

struct SettingsView: View {
    @ObservedObject var model: WallpaperModel
    @State private var libraryBytes: Int64 = 0
    @State private var cacheBytes: Int64 = 0
    @State private var didClearCaches = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Settings")
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                Text("Control playback, power usage, display quality, and wallpaper sources.")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.62))
            }

            SettingsSection(title: "Playback") {
                SettingsToggleRow(
                    title: "Motion",
                    description: "Allow animated wallpapers to play.",
                    symbol: "play.fill",
                    isOn: $model.isPlaying
                )
                SettingsSpeedRow(speed: $model.playbackSpeed)
                SettingsPickerRow(
                    title: "Video scaling",
                    description: "Fill crops edges to cover the whole display; Fit shows the entire frame.",
                    symbol: "aspectratio",
                    selection: $model.videoScaleMode
                )
                SettingsToggleRow(
                    title: "Pause when an app is full-screen",
                    description: "Pause while another app uses a full-screen window.",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    isOn: $model.pauseOnFullscreen
                )
                SettingsToggleRow(
                    title: "Pause on high CPU usage",
                    description: "Pause after sustained system CPU usage above 80%.",
                    symbol: "gauge.with.dots.needle.67percent",
                    isOn: $model.pauseOnHighCPU,
                    showDivider: false
                )
            }

            SettingsSection(title: "Power & Display") {
                SettingsToggleRow(
                    title: "Reduce quality on battery",
                    description: "Use lower frame rate and video quality when running on battery.",
                    symbol: "battery.50percent",
                    isOn: $model.reduceQualityOnBattery
                )
                SettingsToggleRow(
                    title: "Retina rendering",
                    description: "Render wallpaper windows at the display's native scale.",
                    symbol: "sparkles",
                    isOn: $model.retinaRendering,
                    showDivider: false
                )
            }

            SettingsSection(title: "Discover Sources") {
                SettingsTextFieldRow(
                    title: "Wallhaven API Key",
                    description: "Optional key from wallhaven.cc/account — required by Wallhaven for NSFW results.",
                    symbol: "photo.badge.checkmark",
                    placeholder: "Paste your Wallhaven API key",
                    text: $model.wallhavenAPIKey
                )
                SettingsTextFieldRow(
                    title: "Pixabay API Key",
                    description: "Free key from pixabay.com/api/docs — unlocks looping 4K & abstract videos.",
                    symbol: "film.stack",
                    placeholder: "Paste your Pixabay API key",
                    text: $model.pixabayAPIKey
                )
                SettingsTextFieldRow(
                    title: "Pexels API Key",
                    description: "Free key from pexels.com/api — powers Pexels 4K video results.",
                    symbol: "video.badge.plus",
                    placeholder: "Paste your Pexels API key",
                    text: $model.pexelsAPIKey
                )
                SettingsToggleRow(
                    title: "Include NSFW image results",
                    description: "Allow Wallhaven searches to include NSFW and sketchy content.",
                    symbol: "eye.trianglebadge.exclamationmark",
                    isOn: $model.allowNSFWSearch,
                    showDivider: false
                )
            }

            SettingsSection(title: "System") {
                SettingsToggleRow(
                    title: "Keep Animating After Quit",
                    description: "Keep your live wallpaper after choosing Quit. Closing the window already keeps Lumen in the menu bar.",
                    symbol: "sparkles.tv",
                    isOn: $model.keepAnimatingAfterQuit
                )
                SettingsToggleRow(
                    title: "Video Wallpaper",
                    description: "Use selected videos on the desktop and lock screen. This stays enabled when you choose an image.",
                    symbol: "rectangle.on.rectangle",
                    isOn: Binding(
                        get: { model.lockScreenVideoEnabled },
                        set: { enabled in Task { await model.setLockScreenVideo(enabled) } }
                    )
                )
                SettingsToggleRow(
                    title: "Launch at Login",
                    description: "Start Lumen automatically when you sign in.",
                    symbol: "power",
                    isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { model.setLaunchAtLogin($0) }
                    ),
                    showDivider: false
                )
            }

            SettingsSection(title: "Storage & Caches") {
                HStack(spacing: 14) {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 24)
                        .foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Local library & thumbnails")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Library: \(formattedBytes(libraryBytes))  •  Caches: \(formattedBytes(cacheBytes))")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer(minLength: 14)
                    Button(didClearCaches ? "Cleared" : "Clear Caches") {
                        model.clearCaches()
                        didClearCaches = true
                        Task {
                            let summary = await model.storageSummary()
                            libraryBytes = summary.libraryBytes
                            cacheBytes = summary.cacheBytes
                            try? await Task.sleep(for: .seconds(1.5))
                            didClearCaches = false
                        }
                    }
                    .buttonStyle(LiquidButtonStyle())
                }
                .padding(.vertical, 13)
            }

            SettingsSection(title: "About Lumen") {
                HStack {
                    Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")")
                    Spacer()
                    Link(destination: ReleaseUpdateChecker.repositoryURL) {
                        Label("GitHub", systemImage: "arrow.up.right.square")
                    }
                }
                .padding(.vertical, 13)
            }

            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                Text(model.isOnBattery ? "On battery" : "Connected to power")
                Text("•")
                Text("CPU \(Int(model.cpuUsage.rounded()))%")
                if model.isFullscreenAppActive {
                    Text("• Full-screen app detected")
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.58))
        }
        .frame(maxWidth: 820, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .task {
            let summary = await model.storageSummary()
            libraryBytes = summary.libraryBytes
            cacheBytes = summary.cacheBytes
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.5))
                .padding(.bottom, 8)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12)))
        }
    }
}

private struct SettingsSpeedRow: View {
    @Binding var speed: Double
    var showDivider: Bool = true

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "speedometer")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 3) {
                Text("Playback speed")
                    .font(.system(size: 14, weight: .semibold))
                Text("Adjust animation and video playback rate (0.5× to 2.0×).")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer(minLength: 14)
            HStack(spacing: 10) {
                if abs(speed - 1.0) > 0.01 {
                    Button("Reset") { speed = 1.0 }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.12), in: Capsule())
                        .help("Reset speed to 1×")
                }
                Slider(
                    value: Binding(
                        get: { speed },
                        set: { speed = (Foundation.round($0 * 4) / 4) }
                    ),
                    in: 0.5...2.0
                )
                .controlSize(.small)
                .frame(width: 140)
                .accessibilityLabel("Playback speed")
                Text(String(format: "%.2g×", speed))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .frame(width: 36, alignment: .trailing)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.vertical, 13)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(.white.opacity(0.08))
                    .frame(height: 1)
            }
        }
    }
}

private struct SettingsPickerRow: View {
    let title: String
    let description: String
    let symbol: String
    @Binding var selection: VideoScaleMode
    var showDivider: Bool = true

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer(minLength: 14)
            HStack(spacing: 2) {
                ForEach(VideoScaleMode.allCases) { mode in
                    let isSelected = selection == mode
                    Button {
                        selection = mode
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(isSelected ? 1 : 0.72))
                            .frame(minWidth: 44, minHeight: 24)
                            .padding(.horizontal, 6)
                            .background(
                                isSelected ? Color.accentColor : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.12)))
        }
        .padding(.vertical, 13)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(.white.opacity(0.08))
                    .frame(height: 1)
            }
        }
    }
}

private struct SettingsTextFieldRow: View {
    let title: String
    let description: String
    let symbol: String
    let placeholder: String
    @Binding var text: String
    var showDivider: Bool = true

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer(minLength: 14)
            SecureField(placeholder, text: $text)
                .accessibilityLabel(title)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .frame(width: 220, height: 30)
                .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.vertical, 13)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(.white.opacity(0.08))
                    .frame(height: 1)
            }
        }
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let description: String
    let symbol: String
    @Binding var isOn: Bool
    var showDivider: Bool = true

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer(minLength: 14)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityHint(description)
        }
        .padding(.vertical, 13)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(.white.opacity(0.08))
                    .frame(height: 1)
            }
        }
    }
}

struct ImportHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "plus.circle.fill").foregroundStyle(.cyan)
                Text("Add your own wallpapers").font(.system(size: 21, weight: .semibold, design: .rounded))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close import help")
                    .keyboardShortcut(.cancelAction)
            }
            Text("Use the + button in the top bar, Import media on the preview, or drag & drop files or Wallpaper Engine folders directly onto the Lumen window. Lumen copies imported files into its private library so moving the originals won't break your collection.")
                .foregroundStyle(.secondary)
            Divider()
            Text("Supported files & Wallpaper Engine").font(.headline)
            Text("Videos: .mov, .mp4, .m4v, .avi\nImages: .jpg, .jpeg, .png, .heic, .webp\nWallpaper Engine: select a folder with project.json or Steam's workshop/content/431960 directory to import video wallpapers automatically.")
                .foregroundStyle(.secondary)
            Text("Where to get more wallpapers").font(.headline)
            Text("Browse built-in Discover tabs for Wallhaven images, NASA 4K space videos (no API key needed), Pixabay videos, and Pexels videos — or import clips from Mixkit and Wikimedia Commons.")
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(28)
        .frame(width: 490, height: 420)
        .background(.ultraThinMaterial)
    }
}

struct RenameWallpaperView: View {
    @Environment(\.dismiss) private var dismiss
    let wallpaper: Wallpaper
    let onSave: (String) -> Void
    @State private var title: String

    init(wallpaper: Wallpaper, onSave: @escaping (String) -> Void) {
        self.wallpaper = wallpaper
        self.onSave = onSave
        _title = State(initialValue: wallpaper.title)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Rename wallpaper")
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Close")
                    .accessibilityLabel("Close rename wallpaper")
            }

            TextField("Wallpaper name", text: $title)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    guard !trimmedTitle.isEmpty else { return }
                    onSave(trimmedTitle)
                    dismiss()
                }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(trimmedTitle)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedTitle.isEmpty)
            }
        }
        .padding(26)
        .frame(width: 390)
        .background(.ultraThinMaterial)
    }
}

struct GlassTabStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(isSelected ? 1 : 0.7))
            .frame(minWidth: 78, minHeight: 36)
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.97 : 1))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct GlassIconStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .frame(width: 36, height: 36)
            .contentShape(Circle())
            .background(.white.opacity(configuration.isPressed ? 0.18 : 0.09), in: Circle())
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.94 : 1))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct LiquidButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .contentShape(Capsule())
            .background(.black.opacity(0.35), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.2)))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.97 : 1))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
