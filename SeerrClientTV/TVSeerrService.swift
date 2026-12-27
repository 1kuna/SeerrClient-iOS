// TVSeerrService.swift
// SeerrClientTV
//
// Lightweight, tvOS-native Seerr API service powering Discover, Search,
// Requesting (Movies & Full-Season TV with quality profiles), and live Downloads
// on Apple TV.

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
    public private(set) var searchResults: [TVMediaItem] = []
    public private(set) var activeDownloads: [TVDownloadItem] = []
    public private(set) var movieProfiles: [TVQualityProfile] = []
    public private(set) var tvProfiles: [TVQualityProfile] = []
    public private(set) var isLoading: Bool = false
    public private(set) var lastError: String?

    @ObservationIgnored
    private let session: URLSession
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
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                isConnected = true
                lastError = nil
                await refreshAll()
            } else {
                isConnected = false
                sessionCookieHeader = nil
                lastError = "Sign in to Seerr to load Discover."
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
        isConnected = false
        sessionCookieHeader = nil
        trending = []
        popularMovies = []
        popularTV = []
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
        searchResults = await fetchPaged("/api/v1/search?query=\(encoded)&page=1")
    }

    public func requestMedia(_ item: TVMediaItem, profileId: Int?) async throws {
        guard let url = URL(string: "\(baseURL)/api/v1/request") else { throw URLError(.badURL) }
        var body: [String: Any] = [
            "mediaType": item.isTV ? "tv" : "movie",
            "mediaId": item.id,
            "is4k": false
        ]
        if item.isTV {
            body["seasons"] = "all"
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
        await refreshDownloadsOnly()
    }

    public func refreshDownloadsOnly() async {
        activeDownloads = await fetchActiveDownloads()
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
            lastError = error.localizedDescription
            return []
        }
    }

    private func fetchActiveDownloads() async -> [TVDownloadItem] {
        guard let url = URL(string: "\(baseURL)/api/v1/request?take=30&skip=0&filter=all") else { return [] }
        do {
            let (data, _) = try await session.data(for: authorizedRequest(url: url, timeout: 10))
            let reqs = (try? JSONDecoder().decode(TVRequestsResponse.self, from: data).results) ?? []
            var seen = Set<String>()
            var result: [TVDownloadItem] = []
            for r in reqs {
                let items = (r.media?.downloadStatus ?? []) + (r.media?.downloadStatus4k ?? [])
                for d in items where seen.insert(d.id).inserted {
                    result.append(d)
                }
            }
            return result
        } catch {
            return []
        }
    }

    private func fetchProfiles(service: String) async -> [TVQualityProfile] {
        guard let listURL = URL(string: "\(baseURL)/api/v1/service/\(service)") else { return [] }
        do {
            let (listData, _) = try await session.data(for: authorizedRequest(url: listURL, timeout: 10))
            let servers = (try? JSONDecoder().decode([TVServiceServer].self, from: listData)) ?? []
            guard let def = servers.first(where: { $0.isDefault == true }) ?? servers.first,
                  let sid = def.id,
                  let detURL = URL(string: "\(baseURL)/api/v1/service/\(service)/\(sid)") else { return [] }
            let (detData, _) = try await session.data(for: authorizedRequest(url: detURL, timeout: 10))
            return (try? JSONDecoder().decode(TVServiceDetail.self, from: detData).profiles) ?? []
        } catch {
            return []
        }
    }
}
