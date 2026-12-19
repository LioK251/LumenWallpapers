import SwiftUI
import Foundation

struct NASAVideo: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let description: String
    let previewURL: URL?
    let assetManifestURL: URL

    var detailPageURL: URL {
        URL(string: "https://images.nasa.gov/details/\(id)") ?? URL(string: "https://images.nasa.gov")!
    }
}

private struct NASASearchResponse: Decodable {
    let collection: NASACollection
}

private struct NASACollection: Decodable {
    let items: [NASARawItem]
    let links: [NASALink]?
}

private struct NASARawItem: Decodable {
    let href: String
    let data: [NASAItemMetadata]
    let links: [NASALink]?
}

private struct NASAItemMetadata: Decodable {
    let nasa_id: String
    let title: String?
    let description: String?
}

private struct NASALink: Decodable {
    let href: String?
    let rel: String?
    let render: String?
}

enum NASAVideoError: LocalizedError {
    case invalidResponse
    case noPlayableVideo
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "NASA media library returned an unexpected response."
        case .noPlayableVideo: return "This NASA entry doesn't have a downloadable MP4 video."
        case .http(let code): return "NASA media request failed (HTTP \(code))."
        }
    }
}

enum NASAVideoAPI {
    static let defaultQuery = "4k earth aurora space"

    static func search(query: String, page: Int = 1) async throws -> (items: [NASAVideo], hasMore: Bool) {
        var components = URLComponents(string: "https://images-api.nasa.gov/search")!
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        components.queryItems = [
            URLQueryItem(name: "media_type", value: "video"),
            URLQueryItem(name: "q", value: trimmed.isEmpty ? defaultQuery : trimmed),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "page_size", value: "24")
        ]

        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NASAVideoError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw NASAVideoError.http(http.statusCode) }

        let decoded = try JSONDecoder().decode(NASASearchResponse.self, from: data)
        var seen = Set<String>()
        let items: [NASAVideo] = decoded.collection.items.compactMap { raw in
            guard let meta = raw.data.first,
                  let manifestURL = sanitizedURL(raw.href),
                  seen.insert(meta.nasa_id).inserted else { return nil }
            let previewString = raw.links?.first(where: { $0.rel == "preview" || $0.render == "image" })?.href
            let title = (meta.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return NASAVideo(
                id: meta.nasa_id,
                title: title.isEmpty ? "NASA \(meta.nasa_id)" : title,
                description: (meta.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                previewURL: previewString.flatMap(sanitizedURL),
                assetManifestURL: manifestURL
            )
        }
        let hasMore = decoded.collection.links?.contains { $0.rel == "next" } ?? false
        return (items, hasMore)
    }

    static func resolveVideoURL(for video: NASAVideo) async throws -> URL {
        var request = URLRequest(url: video.assetManifestURL)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NASAVideoError.invalidResponse
        }
        let assetStrings = try JSONDecoder().decode([String].self, from: data)
        guard let best = selectBestMP4URL(from: assetStrings) else {
            throw NASAVideoError.noPlayableVideo
        }
        return best
    }

    static func selectBestMP4URL(from candidates: [String]) -> URL? {
        let mp4s = candidates.filter {
            let lower = $0.lowercased()
            return lower.hasSuffix(".mp4") && (lower.hasPrefix("https://") || lower.hasPrefix("http://"))
        }
        guard !mp4s.isEmpty else { return nil }

        let priorities: [(String) -> Bool] = [
            { $0.lowercased().contains("~large.mp4") },
            { $0.lowercased().contains("~orig.mp4") },
            { $0.lowercased().contains("~medium.mp4") },
            { !$0.lowercased().contains("~mobile.mp4") && !$0.lowercased().contains("~preview.mp4") },
            { _ in true }
        ]

        for matcher in priorities {
            if let match = mp4s.first(where: matcher), let url = sanitizedURL(match) {
                return url
            }
        }
        return nil
    }

    static func sanitizedURL(_ raw: String) -> URL? {
        if let direct = URL(string: raw), direct.scheme != nil {
            return direct
        }
        let escaped = raw.replacingOccurrences(of: " ", with: "%20")
        return URL(string: escaped)
    }
}

@MainActor
final class NASABrowseModel: ObservableObject {
    @Published var query: String = ""
    @Published private(set) var results: [NASAVideo] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private var currentPage = 1
    private var hasMorePages = false
    private var searchTask: Task<Void, Never>?
    private var searchID = UUID()
    private let search: (String, Int) async throws -> (items: [NASAVideo], hasMore: Bool)

    init(search: @escaping (String, Int) async throws -> (items: [NASAVideo], hasMore: Bool) = {
        try await NASAVideoAPI.search(query: $0, page: $1)
    }) {
        self.search = search
    }

    func runSearch() {
        searchTask?.cancel()
        searchID = UUID()
        results = []
        currentPage = 1
        hasMorePages = false
        errorMessage = nil
        let q = query
        let id = searchID
        isLoading = true
        searchTask = Task { [weak self] in
            await self?.performSearch(query: q, page: 1, append: false, searchID: id)
        }
    }

    func loadMoreIfNeeded(currentItem item: NASAVideo) {
        guard !isLoading, hasMorePages, results.last?.id == item.id else { return }
        let q = query
        let nextPage = currentPage + 1
        searchID = UUID()
        let id = searchID
        isLoading = true
        searchTask = Task { [weak self] in
            await self?.performSearch(query: q, page: nextPage, append: true, searchID: id)
        }
    }

    private func performSearch(query: String, page: Int, append: Bool, searchID: UUID) async {
        guard searchID == self.searchID else { return }
        isLoading = true
        errorMessage = nil
        do {
            let (items, hasMore) = try await search(query, page)
            guard !Task.isCancelled, searchID == self.searchID else { return }
            currentPage = page
            hasMorePages = hasMore
            if append {
                var seen = Set(results.map(\.id))
                let unique = items.filter { seen.insert($0.id).inserted }
                results.append(contentsOf: unique)
            } else {
                var seen = Set<String>()
                results = items.filter { seen.insert($0.id).inserted }
            }
        } catch {
            if !Task.isCancelled, searchID == self.searchID {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        if searchID == self.searchID { isLoading = false }
    }
}
