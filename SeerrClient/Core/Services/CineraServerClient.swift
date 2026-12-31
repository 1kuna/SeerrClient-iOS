import Foundation
import Observation

struct CineraRecommendations: Decodable {
    let shelves: [CineraRecommendationShelf]
}

struct CineraRecommendationShelf: Decodable {
    let title: String
    let items: [CineraRecommendationItem]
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
        request.timeoutInterval = 8
        let response = try? await send(request, decoding: CineraRecommendations.self)
        guard !Task.isCancelled, refreshID == id, recommendationsURL(jellyfin: jellyfin) == url else { return }
        shelfURL = url
        storedShelves = response?.shelves.filter { !$0.items.isEmpty } ?? []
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

    private func gatewayURL(path: String, jellyfin: JellyfinService) -> URL? {
        guard let token = jellyfin.accessToken, !token.isEmpty else { return nil }
        let base = PlayNowService.shared.activeBaseURL()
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
