import SwiftUI
import AppKit

struct DiscoverView: View {
    @ObservedObject var model: WallpaperModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Discover")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                Spacer()
                HStack(spacing: 2) {
                    ForEach(DiscoverSource.allCases) { source in
                        let isSelected = model.discoverSource == source
                        Button {
                            model.discoverSource = source
                        } label: {
                            Text(source.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(isSelected ? 1 : 0.72))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 28)
                                .background(
                                    isSelected ? Color.white.opacity(0.2) : Color.clear,
                                    in: Capsule()
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(.black.opacity(0.28), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.14)))
            }

            switch model.discoverSource {
            case .wallhaven:
                WallhavenDiscoverPane(model: model, browse: model.wallhavenBrowse)
            case .nasa:
                NASADiscoverPane(model: model, browse: model.nasaBrowse)
            case .pixabay:
                PixabayDiscoverPane(model: model, browse: model.pixabayBrowse)
            case .pexels:
                PexelsDiscoverPane(model: model, browse: model.pexelsBrowse)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DiscoverPresetChips: View {
    let presets: [String]
    let currentQuery: String
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { preset in
                    let isActive = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare(preset) == .orderedSame
                    Button(preset) {
                        onSelect(preset)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(isActive ? 1 : 0.78))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(isActive ? Color.white.opacity(0.22) : Color.black.opacity(0.24), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(isActive ? 0.35 : 0.14)))
                }
            }
        }
    }
}

struct WallpaperSearchRow: View {
    let prompt: String
    @Binding var query: String
    let search: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .accessibilityHidden(true)
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit(search)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(.black.opacity(0.2), in: Capsule())
            .frame(maxWidth: 380)

            Button("Search", action: search)
                .buttonStyle(LiquidButtonStyle())
        }
    }
}

struct WallhavenDiscoverPane: View {
    @ObservedObject var model: WallpaperModel
    @ObservedObject var browse: WallhavenBrowseModel
    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 18)]
    private let presets = ["Cyberpunk", "Nature", "Space", "Abstract", "Minimal", "Anime", "City Night", "Sci-Fi"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Wallpaper images")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Link("Browse on wallhaven.cc ↗", destination: URL(string: "https://wallhaven.cc")!)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }

            WallpaperSearchRow(prompt: "Search Wallhaven (e.g. \"cyberpunk\", \"nature\")", query: $browse.query) {
                browse.runSearch(includeNSFW: model.allowNSFWSearch, apiKey: model.wallhavenAPIKey)
            }

            DiscoverPresetChips(presets: presets, currentQuery: browse.query) { preset in
                browse.query = preset
                browse.runSearch(includeNSFW: model.allowNSFWSearch, apiKey: model.wallhavenAPIKey)
            }

            Text(model.allowNSFWSearch ? "Wallhaven results include NSFW and sketchy content. Wallpapers are community-submitted — tap a card's link to check the uploader's terms before commercial use." : "SFW results only, pulled from Wallhaven's public API. Wallpapers are community-submitted — tap a card's link to check the uploader's terms before commercial use.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))

            if let error = browse.errorMessage {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
            }

            if browse.results.isEmpty && !browse.isLoading {
                Text("Search above to browse wallpapers you can import into your library.")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.58))
                    .padding(.vertical, 32)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                    ForEach(browse.results) { item in
                        WallhavenCard(item: item, model: model)
                            .onAppear { browse.loadMoreIfNeeded(currentItem: item, includeNSFW: model.allowNSFWSearch, apiKey: model.wallhavenAPIKey) }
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
        .onAppear { if browse.results.isEmpty { browse.runSearch(includeNSFW: model.allowNSFWSearch, apiKey: model.wallhavenAPIKey) } }
        .onChange(of: model.allowNSFWSearch) { _, includeNSFW in
            browse.runSearch(includeNSFW: includeNSFW, apiKey: model.wallhavenAPIKey)
        }
        .onChange(of: model.wallhavenAPIKey) { _, apiKey in
            browse.runSearch(includeNSFW: model.allowNSFWSearch, apiKey: apiKey)
        }
    }
}

struct WallhavenCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: WallhavenWallpaper
    @ObservedObject var model: WallpaperModel
    @State private var isHovered = false
    private var downloadedWallpaper: Wallpaper? {
        model.wallpaperForWallhaven(item)
    }
    private var isDownloading: Bool {
        model.isDownloading(key: "wallhaven-\(item.id)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Button(action: useWallpaper) {
                    CachedAsyncImage(url: URL(string: item.thumbs.large))
                        .frame(width: 220, height: 132)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .contentShape(RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .disabled(isDownloading)
                .accessibilityLabel("\(downloadedWallpaper == nil ? "Download and use" : "Use") \(item.resolution) wallpaper")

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
            Text(item.resolution)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Link("View on Wallhaven", destination: URL(string: item.url) ?? URL(string: "https://wallhaven.cc")!)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(width: 220, alignment: .leading)
        .scaleEffect(reduceMotion ? 1 : (isHovered ? 1.015 : 1))
        .opacity(isHovered ? 1 : 0.96)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private func useWallpaper() {
        guard !isDownloading else { return }
        Task {
            if let downloadedWallpaper {
                _ = await model.select(downloadedWallpaper)
            } else {
                _ = await model.downloadWallhaven(item)
            }
        }
    }
}

struct DiscoverRemoveButton: View {
    let wallpaper: Wallpaper?
    @ObservedObject var model: WallpaperModel
    @State private var pendingRemoval: Wallpaper?

    var body: some View {
        ZStack {
            if let wallpaper {
                Button {
                    pendingRemoval = wallpaper
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(CardActionButtonStyle())
                .help("Remove downloaded wallpaper")
                .accessibilityLabel("Remove \(wallpaper.title)")
            }
        }
        .alert("Remove wallpaper?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        )) {
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
            Button("Remove", role: .destructive) {
                if let pendingRemoval { Task { await model.remove(pendingRemoval) } }
                pendingRemoval = nil
            }
        } message: {
            Text("\(pendingRemoval?.title ?? "This wallpaper") will be removed from My Library.")
        }
    }
}
