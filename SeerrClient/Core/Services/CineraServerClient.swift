import Foundation
import Observation

enum CineraRatingTier: String, Codable, CaseIterable, Sendable {
    case dislike, like, love

    var label: String {
        switch self {
        case .dislike: "Not for me"
        case .like: "Liked"
        case .love: "Loved"
        }
    }

    func symbol(selected: Bool) -> String {
        let name: String
        switch self {
        case .dislike: name = "hand.thumbsdown"
        case .like: name = "hand.thumbsup"
        case .love: name = "heart"
        }
        return selected ? name + ".fill" : name
    }
}

struct CineraHistory: Decodable {
    let watchedTmdbIds: Set<Int>?
    let ratings: [String: CineraRatingTier]

    private enum CodingKeys: String, CodingKey {
        case watchedTmdbIds, ratings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawRatings = try container.decodeIfPresent([String: String].self, forKey: .ratings) ?? [:]
        ratings = rawRatings.compactMapValues(CineraRatingTier.init(rawValue:))

        if var ids = try? container.nestedUnkeyedContainer(forKey: .watchedTmdbIds) {
            var watched = Set<Int>()
            while !ids.isAtEnd {
                let value = try ids.superDecoder().singleValueContainer()
                if let id = (try? value.decode(Int.self)) ?? (try? value.decode(String.self)).flatMap(Int.init) {
                    watched.insert(id)
                }
            }
            watchedTmdbIds = watched
        } else {
            watchedTmdbIds = nil
        }
    }
}

struct CineraRatingUpdate: Encodable {
    let tmdbId: Int
    let mediaType: String
    let title: String
    let tier: CineraRatingTier?

    private enum CodingKeys: String, CodingKey {
        case tmdbId, mediaType, title, tier
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tmdbId, forKey: .tmdbId)
        try container.encode(mediaType, forKey: .mediaType)
        try container.encode(title, forKey: .title)
        try container.encode(tier, forKey: .tier)
    }
}

struct CineraRecommendations: Decodable {
    let shelves: [CineraRecommendationShelf]
}

struct CineraRecommendationShelf: Decodable {
    let title: String
    let items: [CineraRecommendationItem]

    var reasons: [String: String] {
        items.reduce(into: [:]) { reasons, item in
            if let reason = item.reason, !reason.isEmpty {
                reasons["\(item.mediaType)-\(item.tmdbId)"] = reason
            }
        }
    }
}

struct CineraRecommendationItem: Decodable {
    let tmdbId: Int
    let mediaType: String
    let title: String?
    let posterPath: String?
    let backdropPath: String?
    let overview: String?
    let releaseDate: String?
    let voteAverage: Double?
    let year: String?
    let reason: String?

    var displayDate: String? { releaseDate ?? year }

    #if os(iOS)
    var discoverItem: DiscoverMediaItem {
        DiscoverMediaItem(
            id: tmdbId, tmdbId: tmdbId, mediaType: mediaType, title: title,
            name: nil, posterPath: posterPath, backdropPath: backdropPath,
            overview: overview, voteAverage: voteAverage, releaseDate: displayDate,
            firstAirDate: nil, genreIds: nil, mediaInfo: nil
        )
    }
    #else
    var tvMediaItem: TVMediaItem {
        TVMediaItem(
            id: tmdbId, mediaType: mediaType, title: title, name: nil,
            overview: overview, posterPath: posterPath, backdropPath: backdropPath,
            releaseDate: displayDate, firstAirDate: nil, voteAverage: voteAverage, mediaInfo: nil
        )
    }
    #endif
}

struct CineraImportResult: Decodable {
    let ok: Bool
    let imported: Int
    let skipped: Int
}

enum CineraImportProvider: String, CaseIterable, Identifiable, Sendable {
    case netflix, letterboxd, trakt, simkl

    var id: Self { self }
    var isCSV: Bool { self == .netflix || self == .letterboxd }
    var label: String {
        switch self {
        case .netflix: "Netflix CSV"
        case .letterboxd: "Letterboxd CSV"
        case .trakt: "Trakt JSON"
        case .simkl: "Simkl JSON"
        }
    }
}

@Observable
@MainActor
final class CineraServerClient {
    static let shared = CineraServerClient()

    private var storedShelves: [CineraRecommendationShelf] = []
    private var shelfURL: URL?
    @ObservationIgnored private var refreshID = UUID()
    @ObservationIgnored private var pendingHDR: Task<Void, Never>?

    var shelves: [CineraRecommendationShelf] {
        guard let current = recommendationsURL(jellyfin: .shared), current == shelfURL else { return [] }
        return storedShelves
    }

    private init() {}

    func refreshRecommendations(jellyfin: JellyfinService) async {
        guard let url = recommendationsURL(jellyfin: jellyfin) else { return }
        let id = UUID()
        refreshID = id
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        let response = try? await send(request, decoding: CineraRecommendations.self)
        guard !Task.isCancelled, refreshID == id, recommendationsURL(jellyfin: jellyfin) == url else { return }
        guard let response else { return }
        shelfURL = url
        storedShelves = response.shelves.filter { !$0.items.isEmpty }
    }

    func removeRecommendedItem(mediaType: String, tmdbId: Int) {
        storedShelves = storedShelves.compactMap { shelf in
            let remaining = shelf.items.filter { !($0.tmdbId == tmdbId && $0.mediaType == mediaType) }
            return remaining.isEmpty ? nil : CineraRecommendationShelf(title: shelf.title, items: remaining)
        }
    }

    func removeFromContinueWatching(item: JellyfinItem, jellyfin: JellyfinService) async throws {
        let token = jellyfin.accessToken
        let detail = jellyfin.ratingIdentity(for: item)
        try await jellyfin.removeResumeItem(item) {
            if let url = gatewayURL(path: "/api/continue-watching/remove", jellyfin: jellyfin) {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 8
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                var body: [String: Any] = ["itemId": item.id, "title": detail?.displayTitle ?? item.seriesName ?? item.name]
                if let tmdbId = detail?.tmdbId { body["tmdbId"] = tmdbId }
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                do {
                    let result = try await send(request, decoding: ResumeRemovalResponse.self)
                    guard result.ok else { throw RequestError.failed }
                    return
                } catch RequestError.unavailable {
                    // This gateway predates resume removal.
                } catch let error as URLError where error.code != .cancelled {
                    // The media server may still be reachable directly.
                }
            }
            guard jellyfin.accessToken == token else { throw CancellationError() }
            try await jellyfin.resetResumePosition(itemID: item.id)
        }
    }

    private struct ResumeRemovalResponse: Decodable {
        let ok: Bool
    }

    func importHistory(provider: CineraImportProvider, data: Data, jellyfin: JellyfinService) async throws -> CineraImportResult {
        guard let url = gatewayURL(path: "/api/import/\(provider.rawValue)", jellyfin: jellyfin) else {
            throw RequestError.signInRequired
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue(provider.isCSV ? "text/csv; charset=utf-8" : "application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        let result = try await send(request, decoding: CineraImportResult.self)
        guard result.ok else { throw RequestError.failed }
        return result
    }

    func syncDeviceHDR(preferHDR: Bool, jellyfin: JellyfinService) {
        guard let url = gatewayURL(path: "/api/preferences/device", jellyfin: jellyfin) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 4
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode([
            "deviceId": HandoffManager.shared.myDeviceId,
            "hdr": preferHDR ? "on" : "off"
        ])

        let previous = pendingHDR
        pendingHDR = Task {
            await previous?.value
            guard gatewayURL(path: "/api/preferences/device", jellyfin: jellyfin) == url else { return }
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    private func recommendationsURL(jellyfin: JellyfinService) -> URL? {
        gatewayURL(path: "/api/recommendations", jellyfin: jellyfin)
    }

    func gatewayURL(path: String, jellyfin: JellyfinService, routeManager: NetworkRouteManager? = nil) -> URL? {
        guard let token = jellyfin.accessToken, !token.isEmpty else { return nil }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        var components = URLComponents(string: base + path)
        components?.queryItems = [URLQueryItem(name: "api_key", value: token)]
        return components?.url
    }

    private func send<Response: Decodable>(_ request: URLRequest, decoding type: Response.Type) async throws -> Response {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw RequestError.failed }
        switch status {
        case 200..<300: return try JSONDecoder().decode(type, from: data)
        case 400: throw RequestError.invalidExport
        case 404: throw RequestError.unavailable
        case 413: throw RequestError.exportTooLarge
        default: throw RequestError.failed
        }
    }
}

extension CineraServerClient {
    enum RequestError: LocalizedError {
        case signInRequired, invalidExport, unavailable, exportTooLarge, failed

        var errorDescription: String? {
            switch self {
            case .signInRequired: "Sign in to import watch history."
            case .invalidExport: "This file could not be read as an export from the selected provider."
            case .unavailable: "Watch history import is unavailable on this server."
            case .exportTooLarge: "Choose a watch history export no larger than 32 MB."
            case .failed: "Watch history could not be imported. Try again."
            }
        }
    }
}
