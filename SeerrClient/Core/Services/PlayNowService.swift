// PlayNowService.swift
// SeerrClient & SeerrClientTV
//
// Polls the NAS PlayNow sequential streamer (:8097 on LAN, :10000 on Tailscale
// Funnel) to show Xbox-style "Ready to Start" thresholds on active downloads
// and stream in-progress torrents immediately over HLS.

import Foundation
import Observation

// MARK: - PlayNowItem

public struct PlayNowItem: Codable, Sendable, Identifiable, Hashable {
    public let hash: String
    public let name: String
    public let displayTitle: String?
    public let size: Double?
    public let progress: Double
    public let contiguousProgress: Double
    public let firstLastReady: Bool
    public let readyThreshold: Double
    public let readyToStart: Bool
    public let secondsUntilReady: Int?
    public let dlspeed: Double?
    public let eta: Int?
    public let seeders: Int?
    public let state: String?
    public let durationSeconds: Double?
    public let streamPath: String?

    public var id: String { hash }

    public var thresholdPercentText: String {
        "\(Int((readyThreshold * 100).rounded()))%"
    }

    public var readyCountdownText: String? {
        guard !readyToStart, let secs = secondsUntilReady, secs > 0 else { return nil }
        if secs < 60 { return "~\(secs)s" }
        let mins = secs / 60
        let rem = secs % 60
        return rem > 0 && mins < 10 ? "~\(mins)m \(rem)s" : "~\(mins)m"
    }
}

public struct PlayNowSavedProgress: Codable, Sendable, Hashable {
    public let hash: String?
    public let tmdbId: String?
    public let title: String?
    public let positionSeconds: Double
    public let durationSeconds: Double?
    public let updatedAt: Double?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hash = try c.decodeIfPresent(String.self, forKey: .hash)
        if let s = try? c.decodeIfPresent(String.self, forKey: .tmdbId) {
            tmdbId = s
        } else if let n = try? c.decodeIfPresent(Int.self, forKey: .tmdbId) {
            tmdbId = String(n)
        } else {
            tmdbId = nil
        }
        title = try c.decodeIfPresent(String.self, forKey: .title)
        positionSeconds = (try? c.decode(Double.self, forKey: .positionSeconds)) ?? 0
        durationSeconds = try? c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        updatedAt = try? c.decodeIfPresent(Double.self, forKey: .updatedAt)
    }
}

struct PlayNowStatusResponse: Decodable, Sendable {
    let tvQueues: [TVDownloadQueue]?
    let items: [PlayNowItem]
    let completedNames: [String]?
    let completedTmdbIds: [String]?
    let playNowProgress: [String: PlayNowSavedProgress]?
}

// MARK: - PlayNowService

@Observable
@MainActor
public final class PlayNowService {

    public static let shared = PlayNowService()
    static let requestPollOffsets: [Double] = [1.5, 4, 7, 11, 16]

    private(set) var tvQueues: [TVDownloadQueue] = []
    public private(set) var items: [PlayNowItem] = []
    public private(set) var completedNames: [String] = []
    public private(set) var completedTmdbIds: Set<String> = []
    public private(set) var savedProgress: [String: PlayNowSavedProgress] = [:]

    @ObservationIgnored
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Derives `http://<lanHost>:8097` on LAN or `https://<funnelHost>:10000` on Remote.
    public func activeBaseURL(routeManager: NetworkRouteManager? = nil) -> String {
        let routeManager = routeManager ?? .shared
        if routeManager.activeRoute == .remote {
            let rem = NetworkRouteManager.normalize(routeManager.remoteJellyfinURL)
            if var comps = URLComponents(string: rem), comps.host != nil {
                comps.port = 10000
                comps.path = ""
                return comps.string ?? ""
            }
        }
        let lan = NetworkRouteManager.normalize(routeManager.localJellyfinURL)
        if var comps = URLComponents(string: lan), comps.host != nil {
            comps.port = 8097
            comps.path = ""
            return comps.string ?? ""
        }
        return "http://192.168.0.64:8097"
    }

    public func refresh(jellyfin: JellyfinService? = nil, routeManager: NetworkRouteManager? = nil) async {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return }
        let base = activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/status?api_key=\(token)") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            let decoded = try JSONDecoder().decode(PlayNowStatusResponse.self, from: data)
            tvQueues = decoded.tvQueues ?? []
            items = decoded.items
            completedNames = decoded.completedNames ?? []
            completedTmdbIds = Set(decoded.completedTmdbIds ?? [])
            savedProgress = decoded.playNowProgress ?? [:]
        } catch {
            // Non-fatal: PlayNow is an enhancement on top of normal downloads
        }
    }

    public func savedProgressFor(hash: String? = nil, tmdbId: Int? = nil, title: String? = nil) -> PlayNowSavedProgress? {
        if let hash, !hash.isEmpty, let hit = savedProgress[hash] { return hit }
        let tmdbStr = tmdbId.map(String.init)
        let titleLower = title?.lowercased()
        for v in savedProgress.values {
            if let tmdbStr, let vt = v.tmdbId, vt == tmdbStr { return v }
            if let titleLower, !titleLower.isEmpty, v.title?.lowercased() == titleLower { return v }
        }
        return nil
    }

    public func savePlayNowProgress(
        hash: String,
        tmdbId: Int? = nil,
        title: String,
        positionSeconds: Double,
        durationSeconds: Double? = nil,
        mediaType: String = "movie",
        sessionId: String? = nil,
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil
    ) async {
        guard positionSeconds > 5, let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return }
        let base = activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/playnow/progress?api_key=\(token)") else { return }
        var body: [String: Any] = [
            "hash": hash,
            "title": title,
            "positionSeconds": positionSeconds
        ]
        if let tmdbId { body["tmdbId"] = tmdbId }
        if let sessionId { body["sessionId"] = sessionId }
        body["mediaType"] = mediaType
        if let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 {
            body["durationSeconds"] = durationSeconds
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 5
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await session.data(for: req)
    }

    enum QueueError: LocalizedError {
        case unsupported
        case rejected(String)
        var errorDescription: String? {
            switch self {
            case .unsupported: return "This server does not support TV queues."
            case .rejected(let reason): return reason
            }
        }
    }

    func downloadShow(tmdbId: Int, tvdbId: Int? = nil, title: String, posterPath: String? = nil,
                      profileId: Int? = nil, mode: String? = nil, seasons: [Int]? = nil,
                      episodes: [(seasonNumber: Int, episodeNumber: Int)]? = nil,
                      jellyfin: JellyfinService? = nil) async throws {
        var body: [String: Any] = ["tmdbId": tmdbId, "title": title]
        body["tvdbId"] = tvdbId
        body["posterPath"] = posterPath
        body["profileId"] = profileId
        body["mode"] = mode
        body["seasons"] = seasons
        body["episodes"] = episodes?.map { ["seasonNumber": $0.seasonNumber, "episodeNumber": $0.episodeNumber] }
        do {
            try await postQueue("download-show", body: body, jellyfin: jellyfin)
        } catch QueueError.unsupported where episodes != nil {
            try await downloadEpisodes(tmdbId: tmdbId, tvdbId: tvdbId, title: title,
                                       episodes: episodes ?? [], jellyfin: jellyfin)
        }
    }

    func cancelTVQueue(tmdbId: Int? = nil, seriesId: Int? = nil, jellyfin: JellyfinService? = nil) async throws {
        var body: [String: Any] = [:]
        body["seriesId"] = seriesId
        if seriesId == nil { body["tmdbId"] = tmdbId }
        try await postQueue("queue/cancel", body: body, jellyfin: jellyfin)
    }

    private func postQueue(_ endpoint: String, body: [String: Any], jellyfin: JellyfinService?) async throws {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { throw URLError(.userAuthenticationRequired) }
        guard var parts = URLComponents(string: "\(activeBaseURL())/api/tv/\(endpoint)") else { throw URLError(.badURL) }
        parts.queryItems = [URLQueryItem(name: "api_key", value: token)]
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reason = json?["error"] as? String
        if status == 404 && reason == "not_found" { throw QueueError.unsupported }
        guard (200..<300).contains(status), json?["ok"] as? Bool == true else {
            throw QueueError.rejected(reason ?? "Could not update the TV queue.")
        }
        await refresh(jellyfin: jellyfin)
    }

    public func downloadEpisodes(
        tmdbId: Int,
        tvdbId: Int? = nil,
        title: String,
        episodes: [(seasonNumber: Int, episodeNumber: Int)],
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil
    ) async throws {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else {
            throw URLError(.userAuthenticationRequired)
        }
        let base = activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/tv/download-episodes?api_key=\(token)") else {
            throw URLError(.badURL)
        }
        var body: [String: Any] = [
            "tmdbId": tmdbId,
            "title": title,
            "episodes": episodes.map { ["seasonNumber": $0.seasonNumber, "episodeNumber": $0.episodeNumber] }
        ]
        if let tvdbId { body["tvdbId"] = tvdbId }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 20
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Episode download failed"
            throw NSError(domain: "Cinera", code: (resp as? HTTPURLResponse)?.statusCode ?? 500, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    /// Finds the matching PlayNow telemetry for an active download by release title or size.
    public func match(releaseTitle: String?, mediaTitle: String, size: Double?) -> PlayNowItem? {
        Self.match(in: items, releaseTitle: releaseTitle, mediaTitle: mediaTitle, size: size)
    }

    static func match(in items: [PlayNowItem], releaseTitle: String?, mediaTitle: String, size: Double?) -> PlayNowItem? {
        let normRel = normalize(releaseTitle ?? "")
        let normMed = normalize(mediaTitle)
        if !normRel.isEmpty, let exact = items.first(where: { normalize($0.name) == normRel }) {
            return exact
        }
        if let size, size > 0, let bySize = items.first(where: {
            guard let s = $0.size, s > 0 else { return false }
            return abs(s - size) / size < 0.02
        }) {
            return bySize
        }
        if !normMed.isEmpty {
            return items.first(where: { normalize($0.name).contains(normMed) })
        }
        return nil
    }

    public func streamURL(for item: PlayNowItem, jellyfin: JellyfinService? = nil, routeManager: NetworkRouteManager? = nil) -> URL? {
        guard let path = item.streamPath, let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return nil }
        let base = activeBaseURL(routeManager: routeManager)
        return URL(string: "\(base)\(path)?api_key=\(token)")
    }

    public func logTelemetry(
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil,
        event: String,
        title: String,
        positionSeconds: Double? = nil,
        extra: [String: Any] = [:]
    ) {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return }
        let base = activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/telemetry?api_key=\(token)") else { return }
        #if os(tvOS)
        let platform = "tvOS"
        #elseif os(macOS)
        let platform = "macOS"
        #else
        let platform = "iOS"
        #endif
        var payload: [String: Any] = [
            "platform": platform,
            "event": event,
            "title": title
        ]
        if let pos = positionSeconds, pos.isFinite {
            payload["pos"] = round(pos * 10) / 10
        }
        for (k, v) in extra { payload[k] = v }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 4
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        Task.detached(priority: .background) {
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    private static func normalize(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Strips scene/torrent release tags (e.g. `The.Iron.Giant.1999.Directors.Cut.REPACK.1080p.BluRay.5.1-LAMA`) into a clean title.
    public static func cleanDisplayTitle(_ raw: String?) -> String {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Downloading…"
        }
        var s = raw
        s = s.replacingOccurrences(of: "\\[[^\\]]*\\]", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "[._]+", with: " ", options: .regularExpression)
        let cutPattern = #"(?i)\b((19|20)\d{2}\b(?!\s*\)).*|director'?s?\s*cut\b.*|extended(\s+edition|\s+cut)?\b.*|unrated\b.*|theatrical\b.*|special\s+edition\b.*|remastered\b.*|repack\b.*|proper\b.*|2160p\b.*|1080p\b.*|720p\b.*|480p\b.*|4k\b.*|uhd\b.*|web[- ]?dl\b.*|webrip\b.*|bluray\b.*|blu[- ]?ray\b.*|bdrip\b.*|remux\b.*|hdr10?\+?\b.*|dovi\b.*|hevc\b.*|x265\b.*|x264\b.*|h\s?265\b.*|h\s?264\b.*|10bit\b.*|aac\b.*|ddp?\s?5\s?1\b.*|5\s+1\b.*|atmos\b.*|truehd\b.*|yts\b.*|yify\b.*|rarbg\b.*)"#
        s = s.replacingOccurrences(of: cutPattern, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\(\s*\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+-\s*[A-Za-z0-9]+$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[\s(\[–—:.\-]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? raw : s
    }
}
