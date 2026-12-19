import SwiftUI
import AppKit

struct NASADiscoverPane: View {
    @ObservedObject var model: WallpaperModel
    @ObservedObject var browse: NASABrowseModel
    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 18)]
    private let presets = ["Earth from ISS", "Aurora", "Nebula", "Moon", "Mars", "Sun", "Galaxy", "Time Lapse"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("NASA 4K & HD space videos (no API key required)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Link("NASA Image & Video Library ↗", destination: URL(string: "https://images.nasa.gov")!)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }

            WallpaperSearchRow(prompt: "Search NASA videos (e.g. \"aurora\", \"earth\")", query: $browse.query) {
                browse.runSearch()
            }

            DiscoverPresetChips(presets: presets, currentQuery: browse.query) { preset in
                browse.query = preset
                browse.runSearch()
            }

            Text("Public-domain space and Earth observation videos directly from NASA. Ready to download immediately with no account or API key.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))

            if let error = browse.errorMessage {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
            }

            if browse.results.isEmpty && !browse.isLoading {
                Text("Search above to browse NASA space videos.")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.58))
                    .padding(.vertical, 32)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                    ForEach(browse.results) { item in
                        NASAVideoCard(item: item, model: model)
                            .onAppear { browse.loadMoreIfNeeded(currentItem: item) }
                    }
                }
            }

            if browse.isLoading {
                HStack {
                    Spacer()
                    ProgressView().controlSize(.small)
                    Spacer()
                }
                .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if browse.results.isEmpty {
                browse.runSearch()
            }
        }
    }
}

struct NASAVideoCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: NASAVideo
    @ObservedObject var model: WallpaperModel
    @State private var isHovered = false

    private var downloadedWallpaper: Wallpaper? {
        model.wallpaperForNASA(item)
    }

    private var isDownloading: Bool {
        model.isDownloading(key: "nasa-\(item.id)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Button(action: useWallpaper) {
                    CachedAsyncImage(url: item.previewURL)
                        .frame(width: 220, height: 132)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .contentShape(RoundedRectangle(cornerRadius: 16))
                        .overlay {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .padding(9)
                                .background(.black.opacity(0.42), in: Circle())
                        }
                }
                .buttonStyle(.plain)
                .disabled(isDownloading)
                .accessibilityLabel("\(downloadedWallpaper == nil ? "Download and use" : "Use") \(item.title)")

                Button(action: useWallpaper) {
                    if isDownloading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: downloadedWallpaper == nil ? "arrow.down" : "checkmark")
                    }
                }
                .buttonStyle(CardActionButtonStyle())
                .disabled(isDownloading)
                .padding(9)
                .help(downloadedWallpaper == nil ? "Download and use wallpaper" : "Use downloaded wallpaper")
                .accessibilityLabel(downloadedWallpaper == nil ? "Download and use wallpaper" : "Use downloaded wallpaper")
            }
            .overlay(alignment: .bottomLeading) {
                DiscoverRemoveButton(wallpaper: downloadedWallpaper, model: model)
                    .padding(9)
            }
            Text(item.title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Link("View on NASA", destination: item.detailPageURL)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(width: 220, alignment: .leading)
        .scaleEffect(reduceMotion ? 1 : (isHovered ? 1.015 : 1))
        .opacity(isHovered ? 1 : 0.96)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private func useWallpaper() {
        guard !isDownloading else { return }
        Task {
            if let downloadedWallpaper {
                _ = await model.select(downloadedWallpaper)
            } else {
                _ = await model.downloadNASAVideo(item)
            }
        }
    }
}

struct PixabayDiscoverPane: View {
    @ObservedObject var model: WallpaperModel
    @ObservedObject var browse: PixabayBrowseModel
    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 18)]
    private let presets = ["Abstract", "Neon", "Cyberpunk", "Particles", "Loop", "Space", "Rain", "Ocean"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Pixabay looping & abstract videos")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Link("Get a free Pixabay API key ↗", destination: URL(string: "https://pixabay.com/api/docs/")!)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }

            if model.pixabayAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No Pixabay API key yet")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Pixabay's free API has thousands of Wallpaper Engine-style abstract loops, neon backgrounds, particles, and 4K nature scenes. Paste a free key into Settings → Discover Sources.")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                    HStack(spacing: 10) {
                        Button {
                            model.activeTab = "Settings"
                        } label: {
                            Label("Open Settings", systemImage: "gearshape")
                        }
                        .buttonStyle(LiquidButtonStyle())

                        Button {
                            Task { await model.importWallpaperEngineFolder() }
                        } label: {
                            Label("Import Wallpaper Engine Folder", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(LiquidButtonStyle())
                    }
                }
                .padding(18)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12)))
            } else {
                WallpaperSearchRow(prompt: "Search Pixabay (e.g. \"neon loop\", \"particles\")", query: $browse.query) {
                    browse.runSearch(apiKey: model.pixabayAPIKey)
                }

                DiscoverPresetChips(presets: presets, currentQuery: browse.query) { preset in
                    browse.query = preset
                    browse.runSearch(apiKey: model.pixabayAPIKey)
                }

                Text("Royalty-free motion graphics and 4K loops from Pixabay. Free to use under the Pixabay Content License.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))

                if let error = browse.errorMessage {
                    Text(error)
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                }

                if browse.results.isEmpty && !browse.isLoading {
                    Text("Search above to browse looping video wallpapers.")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.58))
                        .padding(.vertical, 32)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                        ForEach(browse.results) { item in
                            PixabayVideoCard(item: item, model: model)
                                .onAppear { browse.loadMoreIfNeeded(currentItem: item, apiKey: model.pixabayAPIKey) }
                        }
                    }
                }

                if browse.isLoading {
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Spacer()
                    }
                    .padding(.vertical, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if browse.results.isEmpty, !model.pixabayAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                browse.runSearch(apiKey: model.pixabayAPIKey)
            }
        }
        .onChange(of: model.pixabayAPIKey) { _, apiKey in
            if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                browse.runSearch(apiKey: apiKey)
            }
        }
    }
}

struct PixabayVideoCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: PixabayVideo
    @ObservedObject var model: WallpaperModel
    @State private var isHovered = false

    private var downloadedWallpaper: Wallpaper? {
        model.wallpaperForPixabay(item)
    }

    private var isDownloading: Bool {
        model.isDownloading(key: "pixabay-\(item.id)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Button(action: useWallpaper) {
                    CachedAsyncImage(url: item.previewImageURL)
                        .frame(width: 220, height: 132)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .contentShape(RoundedRectangle(cornerRadius: 16))
                        .overlay(alignment: .topLeading) {
                            Text(item.durationLabel)
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.55), in: Capsule())
                                .padding(9)
                        }
                        .overlay {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .padding(9)
                                .background(.black.opacity(0.4), in: Circle())
                        }
                }
                .buttonStyle(.plain)
                .disabled(isDownloading)
                .accessibilityLabel("\(downloadedWallpaper == nil ? "Download and use" : "Use") \(item.displayTitle)")

                Button(action: useWallpaper) {
                    if isDownloading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: downloadedWallpaper == nil ? "arrow.down" : "checkmark")
                    }
                }
                .buttonStyle(CardActionButtonStyle())
                .disabled(isDownloading)
                .padding(9)
                .help(downloadedWallpaper == nil ? "Download and use wallpaper" : "Use downloaded wallpaper")
                .accessibilityLabel(downloadedWallpaper == nil ? "Download and use wallpaper" : "Use downloaded wallpaper")
            }
            .overlay(alignment: .bottomLeading) {
                DiscoverRemoveButton(wallpaper: downloadedWallpaper, model: model)
                    .padding(9)
            }
            Text("\(item.displayTitle) · \(item.resolutionLabel)")
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Link("View on Pixabay", destination: URL(string: item.pageURL) ?? URL(string: "https://pixabay.com")!)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(width: 220, alignment: .leading)
        .scaleEffect(reduceMotion ? 1 : (isHovered ? 1.015 : 1))
        .opacity(isHovered ? 1 : 0.96)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private func useWallpaper() {
        guard !isDownloading else { return }
        Task {
            if let downloadedWallpaper {
                _ = await model.select(downloadedWallpaper)
            } else {
                _ = await model.downloadPixabayVideo(item)
            }
        }
    }
}
