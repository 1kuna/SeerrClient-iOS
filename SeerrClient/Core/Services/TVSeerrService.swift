// TVSeerrService.swift
// Shared Seerr API service for Discover, Search, requests, and live downloads
// on Apple TV and Mac.

import Foundation
import Observation

// MARK: - TVSeerrModels

public struct TVMediaItem: Codable, Sendable, Identifiable, Hashable {
    public let id: Int
    public let mediaType: String?
    public let title: String?
    public let name: String?
    public let overview: String?
    public let posterPath: String?
    public let backdropPath: String?
    public let releaseDate: String?
    public let firstAirDate: String?
    public let voteAverage: Double?
    public let mediaInfo: TVMediaInfo?

    public var displayTitle: String { title ?? name ?? "Untitled" }
    public var isTV: Bool { (mediaType == "tv") || (title == nil && name != nil) }
    public var year: String? {
        let raw = releaseDate ?? firstAirDate ?? ""
        return raw.count >= 4 ? String(raw.prefix(4)) : nil
    }
    public var posterURL: URL? {
        guard let posterPath, !posterPath.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w342\(posterPath)")
    }
    public var backdropURL: URL? {
        guard let backdropPath, !backdropPath.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w1280\(backdropPath)")
    }
}

public struct TVMediaInfo: Codable, Sendable, Hashable {
    public let status: Int?
    public let downloadStatus: [TVDownloadItem]?
    public let downloadStatus4k: [TVDownloadItem]?

    public var allDownloads: [TVDownloadItem] {
        (downloadStatus ?? []) + (downloadStatus4k ?? [])
    }
}

public struct TVDownloadItem: Codable, Sendable, Hashable, Identifiable {
    public let title: String?
    public let size: Double?
    public let sizeLeft: Double?
    public let status: String?
    public let timeLeft: String?
    public let externalId: Int?
    var tmdbId: Int?
    var mediaType: String?

    public var id: String { "\(externalId ?? 0)-\(title ?? "dl")" }
    public var progress: Double {
        guard let size, size > 0 else { return 0 }
        return min(max((size - (sizeLeft ?? size)) / size, 0), 1)
    }
    public var percentageText: String {
        String(format: "%.1f%%", progress * 100.0)
    }
}

public struct TVPagedResponse: Codable, Sendable {
    public let results: [TVMediaItem]?
}

public struct TVQualityProfile: Codable, Sendable, Identifiable, Hashable {
    public let id: Int
    public let name: String
}

public struct TVActiveRequest: Codable, Sendable, Identifiable, Hashable {
    public let id: Int
    public let status: Int?
    public let type: String?
    public let is4k: Bool?
    public let media: TVRequestMedia?
}

public struct TVRequestMedia: Codable, Sendable, Hashable {
    public let tmdbId: Int?
    public let status: Int?
    public let downloadStatus: [TVDownloadItem]?
    public let downloadStatus4k: [TVDownloadItem]?
}

public struct TVRequestsResponse: Codable, Sendable {
    public let results: [TVActiveRequest]?
}

public struct TVServiceServer: Codable, Sendable {
    public let id: Int?
    public let isDefault: Bool?
}

public struct TVServiceDetail: Codable, Sendable {
    public let profiles: [TVQualityProfile]?
}

// MARK: - TVSeerrService

@Observable
@MainActor
public final class TVSeerrService {

    public static let shared = TVSeerrService()

    public var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: Keys.serverURL) }
    }
    public private(set) var username: String? {
        didSet { UserDefaults.standard.set(username, forKey: Keys.username) }
    }
    public private(set) var isConnected: Bool = false

    public private(set) var trending: [TVMediaItem] = []
    public private(set) var popularMovies: [TVMediaItem] = []
    public private(set) var popularTV: [TVMediaItem] = []
    public private(set) var watchlist: [TVMediaItem] = []
    @ObservationIgnored private var watchlistRevision = 0
    @ObservationIgnored private var watchlistRemovals: Set<String> = []
    public private(set) var searchResults: [TVMediaItem] = []
    public private(set) var activeDownloads: [TVDownloadItem] = []
    public private(set) var movieProfiles: [TVQualityProfile] = []
    public private(set) var tvProfiles: [TVQualityProfile] = []
    public private(set) var isLoading: Bool = false
    public private(set) var lastError: String?

    @ObservationIgnored
    private let session: URLSession
    @ObservationIgnored
    private var requestPollTask: Task<Void, Never>?
    @ObservationIgnored
    private var sessionCookieHeader: String? {
        didSet { UserDefaults.standard.set(sessionCookieHeader, forKey: Keys.sessionCookie) }
    }

    private enum Keys {
        static let serverURL = "SeerrClientTV.seerr.serverURL"
        static let username = "SeerrClientTV.seerr.username"
        static let sessionCookie = "SeerrClientTV.seerr.sessionCookie"
    }

    public init() {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        self.session = URLSession(configuration: config)

        let d = UserDefaults.standard
        self.serverURL = d.string(forKey: Keys.serverURL) ?? "http://192.168.0.64:5055"
        self.username = d.string(forKey: Keys.username)
        self.sessionCookieHeader = d.string(forKey: Keys.sessionCookie)
        self.isConnected = !(self.sessionCookieHeader ?? "").isEmpty
    }

    public var baseURL: String {
        var s = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.isEmpty && !s.contains("://") { s = "http://\(s)" }
        return s
    }

    private func authorizedRequest(url: URL, method: String = "GET", timeout: TimeInterval = 10) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let cookie = sessionCookieHeader, !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        return req
    }

    public func checkExistingSession() async {
        guard !baseURL.isEmpty, let url = URL(string: "\(baseURL)/api/v1/auth/me") else { return }
        let req = authorizedRequest(url: url, timeout: 8)
        do {
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                lastError = "Unexpected response from Seerr."
                return
            }
            if (200..<300).contains(http.statusCode) {
                isConnected = true
                lastError = nil
                await refreshAll()
            } else if http.statusCode == 401 || http.statusCode == 403 {
                isConnected = false
                sessionCookieHeader = nil
                lastError = "Sign in to Seerr to load Discover."
            } else {
                lastError = "Seerr returned HTTP \(http.statusCode)."
            }
        } catch {
            lastError = "Couldn't reach Seerr (\(baseURL)): \(error.localizedDescription)"
        }
    }

    public func signInWithJellyfin(seerrURL: String, username: String, password: String) async throws {
        self.serverURL = seerrURL
        guard let url = URL(string: "\(baseURL)/api/v1/auth/jellyfin") else {
            throw URLError(.badURL)
        }
        var req = authorizedRequest(url: url, method: "POST", timeout: 15)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["username": username, "password": password])

        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.userAuthenticationRequired)
        }
        if let headerFields = http.allHeaderFields as? [String: String] {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
            if !cookies.isEmpty {
                let cookiePairs = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                self.sessionCookieHeader = cookiePairs
            }
        }
        self.username = username
        self.isConnected = true
        self.lastError = nil
        await refreshAll()
    }

    public func signOut() {
        requestPollTask?.cancel()
        requestPollTask = nil
        isConnected = false
        sessionCookieHeader = nil
        trending = []
        popularMovies = []
        popularTV = []
        watchlist = []
        watchlistRevision += 1
        watchlistRemovals.removeAll()
        activeDownloads = []
    }

    public func refreshAll() async {
        if !isConnected {
            await checkExistingSession()
            guard isConnected else { return }
        }
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        // Load each Discover shelf independently so the UI populates in <300ms
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                let tr = await self.fetchPaged("/api/v1/discover/trending?page=1")
                if !tr.isEmpty { self.trending = tr }
            }
            group.addTask { @MainActor in
                let mv = await self.fetchPaged("/api/v1/discover/movies?page=1")
                if !mv.isEmpty { self.popularMovies = mv }
            }
            group.addTask { @MainActor in
                let shows = await self.fetchPaged("/api/v1/discover/tv?page=1")
                if !shows.isEmpty { self.popularTV = shows }
            }
            group.addTask { @MainActor in
                self.activeDownloads = await self.fetchActiveDownloads()
            }
            group.addTask { @MainActor in
                self.movieProfiles = await self.fetchProfiles(service: "radarr")
            }
            group.addTask { @MainActor in
                self.tvProfiles = await self.fetchProfiles(service: "sonarr")
            }
            group.addTask { @MainActor in
                await self.refreshWatchlist()
            }
        }

        if trending.isEmpty && popularMovies.isEmpty && popularTV.isEmpty && lastError == nil {
            lastError = "No Discover items returned from Seerr."
        }
    }

    public func search(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            searchResults = []
            return
        }
        let results = await fetchPaged("/api/v1/search?query=\(encoded)&page=1")
        guard !Task.isCancelled else { return }
        searchResults = results
    }

    public func requestMedia(_ item: TVMediaItem, profileId: Int?, seasons: [Int]? = nil) async throws {
        guard let url = URL(string: "\(baseURL)/api/v1/request") else { throw URLError(.badURL) }
        var body: [String: Any] = [
            "mediaType": item.isTV ? "tv" : "movie",
            "mediaId": item.id,
            "is4k": false
        ]
        if item.isTV {
            if let seasons { body["seasons"] = seasons } else { body["seasons"] = "all" }
        }
        if let profileId {
            body["profileId"] = profileId
        }

        var req = authorizedRequest(url: url, method: "POST", timeout: 15)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.cannotLoadFromNetwork)
        }
        let clock = ContinuousClock()
        let start = clock.now
        requestPollTask?.cancel()
        requestPollTask = Task { @MainActor [weak self] in
            for offset in [0] + PlayNowService.requestPollOffsets {
                try? await clock.sleep(until: start + .seconds(offset))
                guard let self, !Task.isCancelled, self.isConnected else { return }
                async let playNowRefresh: Void = PlayNowService.shared.refresh()
                await self.refreshDownloadsOnly()
                await playNowRefresh
            }
        }
    }

    public func refreshDownloadsOnly() async {
        let downloads = await fetchActiveDownloads()
        guard !Task.isCancelled, isConnected else { return }
        activeDownloads = downloads
    }

    public func isInWatchlist(_ item: TVMediaItem) -> Bool {
        watchlist.contains { $0.id == item.id && $0.isTV == item.isTV }
    }

    public func refreshWatchlist() async {
        watchlistRevision += 1
        let revision = watchlistRevision
        struct WLRow: Decodable {
            let tmdbId: Int
            let mediaType: String
            let title: String?
        }
        struct WLResp: Decodable {
            let totalPages: Int?
            let results: [WLRow]?
        }
        do {
            var allRows: [WLRow] = []
            var seenKeys = Set<String>()
            var page = 1
            var totalPages = 1

            while page <= totalPages {
                guard let url = URL(string: "\(baseURL)/api/v1/discover/watchlist?page=\(page)") else { return }
                let (data, resp) = try await session.data(for: authorizedRequest(url: url, timeout: 10))
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
                let decoded = try JSONDecoder().decode(WLResp.self, from: data)
                if page == 1 {
                    totalPages = max(1, decoded.totalPages ?? 1)
                }
                for row in decoded.results ?? [] {
                    let kind = row.mediaType.lowercased() == "tv" ? "tv" : "movie"
                    let key = "\(kind)-\(row.tmdbId)"
                    if seenKeys.insert(key).inserted {
                        allRows.append(row)
                    }
                }
                page += 1
            }

            var hydrated: [TVMediaItem] = []
            await withTaskGroup(of: TVMediaItem?.self) { group in
                for row in allRows {
                    group.addTask { [weak self] in
                        guard let self else { return nil }
                        let kind = row.mediaType.lowercased() == "tv" ? "tv" : "movie"
                        guard let detURL = URL(string: "\(await self.baseURL)/api/v1/\(kind)/\(row.tmdbId)") else { return nil }
                        let req = await self.authorizedRequest(url: detURL, timeout: 8)
                        guard let (d, r) = try? await self.session.data(for: req),
                              let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode),
                              let item = try? JSONDecoder().decode(TVMediaItem.self, from: d) else {
                            return TVMediaItem(
                                id: row.tmdbId,
                                mediaType: kind,
                                title: kind == "movie" ? row.title : nil,
                                name: kind == "tv" ? row.title : nil,
                                overview: nil,
                                posterPath: nil,
                                backdropPath: nil,
                                releaseDate: nil,
                                firstAirDate: nil,
                                voteAverage: nil,
                                mediaInfo: nil
                            )
                        }
                        return TVMediaItem(
                            id: row.tmdbId,
                            mediaType: kind,
                            title: item.title,
                            name: item.name,
                            overview: item.overview,
                            posterPath: item.posterPath,
                            backdropPath: item.backdropPath,
                            releaseDate: item.releaseDate,
                            firstAirDate: item.firstAirDate,
                            voteAverage: item.voteAverage,
                            mediaInfo: item.mediaInfo
                        )
                    }
                }
                for await item in group {
                    if let item { hydrated.append(item) }
                }
            }
            // Preserve server ordering
            let byKey = Dictionary(
                hydrated.map { ("\($0.isTV ? "tv" : "movie")-\($0.id)", $0) },
                uniquingKeysWith: { first, _ in first }
            )
            guard watchlistRevision == revision else { return }
            self.watchlist = allRows.compactMap { row in
                let key = "\(row.mediaType.lowercased() == "tv" ? "tv" : "movie")-\(row.tmdbId)"
                return watchlistRemovals.contains(key) ? nil : byKey[key]
            }
        } catch {}
    }

    public func removeFromWatchlist(tmdbId: Int, isTV: Bool) async {
        let kind = isTV ? "tv" : "movie"
        let key = "\(kind)-\(tmdbId)"
        guard let url = URL(string: "\(baseURL)/api/v1/watchlist/\(tmdbId)?mediaType=\(kind)"),
              watchlistRemovals.insert(key).inserted else { return }
        watchlistRevision += 1
        watchlist.removeAll { $0.id == tmdbId && $0.isTV == isTV }
        let response = try? await session.data(for: authorizedRequest(url: url, method: "DELETE", timeout: 10))
        guard watchlistRemovals.remove(key) != nil else { return }
        watchlistRevision += 1
        if let http = response?.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode) || http.statusCode == 404 {
            return
        }
        await refreshWatchlist()
    }

    public func toggleWatchlist(_ item: TVMediaItem) async {
        let kind = item.isTV ? "tv" : "movie"
        guard !watchlistRemovals.contains("\(kind)-\(item.id)") else { return }
        if isInWatchlist(item) {
            await removeFromWatchlist(tmdbId: item.id, isTV: item.isTV)
        } else {
            guard let url = URL(string: "\(baseURL)/api/v1/watchlist") else { return }
            var req = authorizedRequest(url: url, method: "POST", timeout: 10)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "tmdbId": item.id,
                "mediaType": kind,
                "title": item.displayTitle
            ])
            guard let (_, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) || http.statusCode == 409 else {
                return
            }
            if !isInWatchlist(item) {
                watchlistRevision += 1
                watchlist.insert(item, at: 0)
            }
        }
    }

    public func fetchSimilar(tmdbId: Int, isTV: Bool) async -> [TVMediaItem] {
        guard isConnected, !baseURL.isEmpty, tmdbId > 0 else { return [] }
        let kind = isTV ? "tv" : "movie"
        async let recs = fetchPaged("/api/v1/\(kind)/\(tmdbId)/recommendations")
        async let sim = fetchPaged("/api/v1/\(kind)/\(tmdbId)/similar")
        let combined = await recs + sim
        var seen: Set<Int> = [tmdbId]
        var merged: [TVMediaItem] = []
        for entry in combined {
            guard seen.insert(entry.id).inserted else { continue }
            merged.append(TVMediaItem(
                id: entry.id,
                mediaType: entry.mediaType ?? kind,
                title: entry.title,
                name: entry.name,
                overview: entry.overview,
                posterPath: entry.posterPath,
                backdropPath: entry.backdropPath,
                releaseDate: entry.releaseDate,
                firstAirDate: entry.firstAirDate,
                voteAverage: entry.voteAverage,
                mediaInfo: entry.mediaInfo
            ))
            if merged.count >= 16 { break }
        }
        return merged
    }

    // MARK: - Private Helpers

    private func fetchPaged(_ path: String) async -> [TVMediaItem] {
        guard let url = URL(string: "\(baseURL)\(path)") else { return [] }
        let req = authorizedRequest(url: url, timeout: 10)
        do {
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
                isConnected = false
                sessionCookieHeader = nil
                lastError = "Seerr session expired — tap Sign In to Seerr."
                return []
            }
            return (try? JSONDecoder().decode(TVPagedResponse.self, from: data).results) ?? []
        } catch {
            if !Task.isCancelled { lastError = error.localizedDescription }
            return []
        }
    }

    private func fetchActiveDownloads() async -> [TVDownloadItem] {
        guard let url = URL(string: "\(baseURL)/api/v1/request?take=200&skip=0&filter=all") else { return activeDownloads }
        do {
            let (data, resp) = try await session.data(for: authorizedRequest(url: url, timeout: 10))
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return activeDownloads
            }
            let decoded = try JSONDecoder().decode(TVRequestsResponse.self, from: data)
            let reqs = decoded.results ?? []
            var seen = Set<String>()
            var result: [TVDownloadItem] = []
            for r in reqs {
                let items = (r.media?.downloadStatus ?? []) + (r.media?.downloadStatus4k ?? [])
                for var download in items where seen.insert(download.id).inserted {
                    download.tmdbId = r.media?.tmdbId
                    download.mediaType = r.type
                    result.append(download)
                }
            }
            return result
        } catch {
            return activeDownloads
        }
    }

    private func fetchProfiles(service: String) async -> [TVQualityProfile] {
        let existing = service == "radarr" ? movieProfiles : tvProfiles
        guard let listURL = URL(string: "\(baseURL)/api/v1/service/\(service)") else { return existing }
        do {
            let (listData, listResp) = try await session.data(for: authorizedRequest(url: listURL, timeout: 10))
            guard let listHTTP = listResp as? HTTPURLResponse, (200..<300).contains(listHTTP.statusCode) else {
                return existing
            }
            let servers = try JSONDecoder().decode([TVServiceServer].self, from: listData)
            guard let def = servers.first(where: { $0.isDefault == true }) ?? servers.first,
                  let sid = def.id,
                  let detURL = URL(string: "\(baseURL)/api/v1/service/\(service)/\(sid)") else { return existing }
            let (detData, detResp) = try await session.data(for: authorizedRequest(url: detURL, timeout: 10))
            guard let detHTTP = detResp as? HTTPURLResponse, (200..<300).contains(detHTTP.statusCode) else {
                return existing
            }
            return try JSONDecoder().decode(TVServiceDetail.self, from: detData).profiles ?? existing
        } catch {
            return existing
        }
    }
}

struct TVShowDetails: Decodable {
    struct Season: Decodable { let seasonNumber: Int }
    struct ExternalIDs: Decodable { let tvdbId: Int? }
    let seasons: [Season]?
    let externalIds: ExternalIDs?
    let numberOfSeasons: Int?
}

struct TVEpisodeInfo: Decodable, Identifiable {
    let episodeNumber: Int
    let name, overview, stillPath, airDate: String?
    var id: Int { episodeNumber }
}

extension TVSeerrService {
    private func tvResource<T: Decodable>(_ path: String) async -> T? {
        guard isConnected, let url = URL(string: "\(baseURL)/api/v1/tv/\(path)"),
              let (data, response) = try? await session.data(for: authorizedRequest(url: url)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func fetchTVDetails(tmdbId: Int) async -> TVShowDetails? {
        await tvResource(String(tmdbId))
    }

    func fetchSeasonEpisodes(tmdbId: Int, seasonNumber: Int) async -> [TVEpisodeInfo] {
        struct Season: Decodable { let episodes: [TVEpisodeInfo] }
        let season: Season? = await tvResource("\(tmdbId)/season/\(seasonNumber)")
        return season?.episodes ?? []
    }
}
