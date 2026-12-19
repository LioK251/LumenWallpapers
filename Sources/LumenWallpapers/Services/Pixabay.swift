import SwiftUI
import Foundation

struct PixabayVideoVariant: Codable, Hashable, Sendable {
    let url: String
    let width: Int
    let height: Int
    let size: Int?
    let thumbnail: String?
}

struct PixabayVideoVariants: Codable, Hashable, Sendable {
    let large: PixabayVideoVariant?
    let medium: PixabayVideoVariant?
    let small: PixabayVideoVariant?
    let tiny: PixabayVideoVariant?

    var all: [PixabayVideoVariant] {
        [large, medium, small, tiny].compactMap { $0 }
    }
}

struct PixabayVideo: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let pageURL: String
    let tags: String
    let duration: Int
    let user: String?
    let videos: PixabayVideoVariants

    /// Highest-resolution downloadable video at or below 4K.
    var bestDownloadFile: PixabayVideoVariant? {
        videos.all.filter {
            !$0.url.isEmpty
                && $0.width > 0
                && $0.height > 0
                && max($0.width, $0.height) <= 3840
                && min($0.width, $0.height) <= 2160
        }.max { ($0.width * $0.height) < ($1.width * $1.height) }
    }

    var previewImageURL: URL? {
        let candidate = [videos.medium?.thumbnail, videos.small?.thumbnail, videos.large?.thumbnail, videos.tiny?.thumbnail]
            .compactMap { $0 }
            .first { !$0.isEmpty }
        return candidate.flatMap(URL.init(string:))
    }

    var displayTitle: String {
        let parts = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return "Pixabay Video \(id)" }
        return parts.prefix(3).map(\.capitalized).joined(separator: " · ")
    }

    var resolutionLabel: String {
        if let best = bestDownloadFile {
            return "\(best.width)×\(best.height)"
        }
        return "Video"
    }

    var durationLabel: String {
        String(format: "%d:%02d", duration / 60, duration % 60)
    }
}

private struct PixabayVideoResponse: Codable {
    let total: Int
    let totalHits: Int
    let hits: [PixabayVideo]
}

enum PixabayError: LocalizedError {
    case missingAPIKey
    case invalidResponse
    case rateLimited
    case unauthorized
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "Add a free Pixabay API key in Settings to browse Pixabay videos."
        case .invalidResponse: return "Pixabay returned an unexpected response."
        case .rateLimited: return "Too many requests to Pixabay — please wait a moment and try again."
        case .unauthorized: return "That Pixabay API key was rejected. Double-check it in Settings."
        case .http(let code): return "Pixabay request failed (HTTP \(code))."
        }
    }
}

enum PixabayAPI {
    static func search(
        query: String,
        page: Int,
        apiKey: String,
        safeSearch: Bool = true
    ) async throws -> (items: [PixabayVideo], hasMore: Bool) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw PixabayError.missingAPIKey }

        var components = URLComponents(string: "https://pixabay.com/api/videos/")!
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var queryItems = [
            URLQueryItem(name: "key", value: trimmedKey),
            URLQueryItem(name: "per_page", value: "24"),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "safesearch", value: safeSearch ? "true" : "false"),
            URLQueryItem(name: "order", value: "popular")
        ]
        if trimmedQuery.isEmpty {
            queryItems.append(URLQueryItem(name: "editors_choice", value: "true"))
        } else {
            queryItems.append(URLQueryItem(name: "q", value: trimmedQuery))
        }
        components.queryItems = queryItems

        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PixabayError.invalidResponse }
        if http.statusCode == 400 || http.statusCode == 401 || http.statusCode == 403 {
            let body = String(decoding: data, as: UTF8.self).lowercased()
            if body.contains("api key") || http.statusCode == 401 || http.statusCode == 403 {
                throw PixabayError.unauthorized
            }
        }
        if http.statusCode == 429 { throw PixabayError.rateLimited }
        guard (200...299).contains(http.statusCode) else { throw PixabayError.http(http.statusCode) }
        let decoded = try JSONDecoder().decode(PixabayVideoResponse.self, from: data)
        let playable = decoded.hits.filter { $0.bestDownloadFile != nil }
        let hasMore = page * 24 < decoded.totalHits && !decoded.hits.isEmpty
        return (playable, hasMore)
    }
}

@MainActor
final class PixabayBrowseModel: ObservableObject {
    @Published var query: String = ""
    @Published private(set) var results: [PixabayVideo] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private var currentPage = 1
    private var hasMorePages = false
    private var searchTask: Task<Void, Never>?
    private var searchID = UUID()
    private let search: (String, Int, String) async throws -> (items: [PixabayVideo], hasMore: Bool)

    init(search: @escaping (String, Int, String) async throws -> (items: [PixabayVideo], hasMore: Bool) = {
        try await PixabayAPI.search(query: $0, page: $1, apiKey: $2)
    }) {
        self.search = search
    }

    func runSearch(apiKey: String) {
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
            await self?.performSearch(query: q, page: 1, append: false, apiKey: apiKey, searchID: id)
        }
    }

    func loadMoreIfNeeded(currentItem item: PixabayVideo, apiKey: String) {
        guard !isLoading, hasMorePages, results.last?.id == item.id else { return }
        let q = query
        let nextPage = currentPage + 1
        searchID = UUID()
        let id = searchID
        isLoading = true
        searchTask = Task { [weak self] in
            await self?.performSearch(query: q, page: nextPage, append: true, apiKey: apiKey, searchID: id)
        }
    }

    private func performSearch(query: String, page: Int, append: Bool, apiKey: String, searchID: UUID) async {
        guard searchID == self.searchID else { return }
        isLoading = true
        errorMessage = nil
        do {
            let (items, hasMore) = try await search(query, page, apiKey)
            guard !Task.isCancelled, searchID == self.searchID else { return }
            currentPage = page
            hasMorePages = hasMore
            if append {
                var seen = Set(results.map(\.id))
                let unique = items.filter { seen.insert($0.id).inserted }
                results.append(contentsOf: unique)
            } else {
                var seen = Set<Int>()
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
