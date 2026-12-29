// PlayNowService.swift
// SeerrClient & SeerrClientTV
//
// Polls the NAS PlayNow sequential streamer (:8097 on LAN, :10000 on Tailscale
// Funnel) to show Xbox-style "Ready to Start" thresholds on active downloads
// and stream in-progress torrents immediately over HLS.

import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - PlayNowItem

public struct PlayNowItem: Codable, Sendable, Identifiable, Hashable {
    public let hash: String
    public let name: String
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

private struct PlayNowStatusResponse: Codable, Sendable {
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
        guard !items.isEmpty else { return nil }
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

    private func normalize(_ raw: String) -> String {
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
        let cutPattern = #"(?i)\b((19|20)\d{2}\b.*|director'?s?\s*cut\b.*|extended(\s+edition|\s+cut)?\b.*|unrated\b.*|theatrical\b.*|special\s+edition\b.*|remastered\b.*|repack\b.*|proper\b.*|2160p\b.*|1080p\b.*|720p\b.*|480p\b.*|4k\b.*|uhd\b.*|web[- ]?dl\b.*|webrip\b.*|bluray\b.*|blu[- ]?ray\b.*|bdrip\b.*|remux\b.*|hdr10?\+?\b.*|dovi\b.*|hevc\b.*|x265\b.*|x264\b.*|h\s?265\b.*|h\s?264\b.*|10bit\b.*|aac\b.*|ddp?\s?5\s?1\b.*|5\s+1\b.*|atmos\b.*|truehd\b.*|yts\b.*|yify\b.*|rarbg\b.*)"#
        s = s.replacingOccurrences(of: cutPattern, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\(\s*\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"-\s*[A-Za-z0-9]+$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:(")))
        return s.isEmpty ? raw : s
    }
}

// MARK: - Cross-Device Live Handoff

public struct HandoffSession: Codable, Sendable, Identifiable, Equatable {
    public var id: String { "\(deviceId)-\(itemId)" }
    public let itemId: String
    public let mediaSourceId: String?
    public let title: String
    public let seriesName: String?
    public let positionSeconds: Double
    public let durationSeconds: Double?
    public let isPlaying: Bool
    public let deviceId: String
    public let deviceName: String
    public let platform: String?
    public let streamURL: String?
    public let streamCodec: String?

    public var displayTitle: String {
        if let s = seriesName, !s.isEmpty { return "\(s) · \(title)" }
        return title
    }

    public var formattedPosition: String {
        let total = max(0, Int(positionSeconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Rewrites a hot HLS stream URL from another device onto the current LAN/Funnel Jellyfin base.
    @MainActor
    public func hotStreamURL(for jellyfin: JellyfinService) -> URL? {
        guard let raw = streamURL, !raw.isEmpty, let parsed = URL(string: raw) else { return nil }
        // Apple AVPlayer can reuse H.264 or HEVC HLS streams directly without respawning FFmpeg!
        let base = jellyfin.normalizedBaseURL
        guard let baseURL = URL(string: base), var comps = URLComponents(url: parsed, resolvingAgainstBaseURL: false) else {
            return parsed
        }
        comps.scheme = baseURL.scheme
        comps.host = baseURL.host
        comps.port = baseURL.port
        return comps.url
    }
}

private struct HandoffCurrentResponse: Decodable {
    let active: HandoffSession?
}

private struct HandoffHeartbeatResponse: Decodable {
    let ok: Bool?
    let shouldPause: Bool?
    let handedOffTo: String?
    let preserveEncoding: Bool?
}

private struct HandoffTakeoverResponse: Decodable {
    let ok: Bool?
    let session: HandoffSession?
}

@Observable
@MainActor
public final class HandoffManager {
    public static let shared = HandoffManager()

    public private(set) var remoteSession: HandoffSession?
    public private(set) var isTakingOver: Bool = false

    @ObservationIgnored
    public let myDeviceId: String
    @ObservationIgnored
    public let myDeviceName: String
    @ObservationIgnored
    public let myPlatform: String

    private init() {
        let key = "KunaSeerr.Handoff.deviceId"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            myDeviceId = existing
        } else {
            let fresh = "apple-\(UUID().uuidString.prefix(8))"
            UserDefaults.standard.set(fresh, forKey: key)
            myDeviceId = fresh
        }
        #if os(tvOS)
        myDeviceName = "Apple TV"
        myPlatform = "tvos"
        #elseif os(macOS)
        myDeviceName = Host.current().localizedName ?? "Mac"
        myPlatform = "macos"
        #else
        if UIDevice.current.userInterfaceIdiom == .pad {
            myDeviceName = "iPad"
            myPlatform = "ipados"
        } else {
            myDeviceName = "iPhone"
            myPlatform = "ios"
        }
        #endif
    }

    public func refresh(jellyfin: JellyfinService? = nil, routeManager: NetworkRouteManager? = nil) async {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else {
            remoteSession = nil
            return
        }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/handoff/current?api_key=\(token)") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            let decoded = try JSONDecoder().decode(HandoffCurrentResponse.self, from: data)
            if let active = decoded.active, active.deviceId != myDeviceId, !active.itemId.isEmpty {
                remoteSession = active
            } else {
                remoteSession = nil
            }
        } catch {}
    }

    public func sendHeartbeat(
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil,
        itemId: String,
        mediaSourceId: String,
        title: String,
        seriesName: String?,
        positionSeconds: Double,
        durationSeconds: Double?,
        isPlaying: Bool,
        streamURL: String?,
        streamCodec: String = "hevc",
        force: Bool = false
    ) async -> (shouldPause: Bool, preserveEncoding: Bool, handedOffTo: String?) {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return (false, false, nil) }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/handoff/heartbeat?api_key=\(token)") else { return (false, false, nil) }
        var body: [String: Any] = [
            "itemId": itemId,
            "mediaSourceId": mediaSourceId,
            "title": title,
            "positionSeconds": positionSeconds,
            "isPlaying": isPlaying,
            "deviceId": myDeviceId,
            "deviceName": myDeviceName,
            "platform": myPlatform,
            "streamCodec": streamCodec,
            "force": force
        ]
        if let seriesName { body["seriesName"] = seriesName }
        if let durationSeconds, durationSeconds.isFinite { body["durationSeconds"] = durationSeconds }
        if let streamURL { body["streamURL"] = streamURL }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 4
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return (false, false, nil) }
            let decoded = try JSONDecoder().decode(HandoffHeartbeatResponse.self, from: data)
            return (decoded.shouldPause ?? false, decoded.preserveEncoding ?? false, decoded.handedOffTo)
        } catch {
            return (false, false, nil)
        }
    }

    public func takeover(
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil,
        reuseStream: Bool
    ) async -> HandoffSession? {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return nil }
        isTakingOver = true
        defer { isTakingOver = false }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/handoff/takeover?api_key=\(token)") else { return nil }
        let body: [String: Any] = [
            "deviceId": myDeviceId,
            "deviceName": myDeviceName,
            "platform": myPlatform,
            "reuseStream": reuseStream
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let decoded = try JSONDecoder().decode(HandoffTakeoverResponse.self, from: data)
            remoteSession = nil
            return decoded.session
        } catch {
            return nil
        }
    }

    public func clear(jellyfin: JellyfinService? = nil, routeManager: NetworkRouteManager? = nil) async {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/handoff/clear?api_key=\(token)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 4
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["deviceId": myDeviceId])
        _ = try? await URLSession.shared.data(for: req)
    }

    /// Removes a movie or TV show from the NAS (Radarr/Sonarr files, qBittorrent torrent,
    /// Seerr media record, and triggers a Jellyfin library refresh).
    public func deleteFromLibrary(
        item: JellyfinItem,
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil
    ) async -> Bool {
        let jellyfin = jellyfin ?? .shared
        guard let token = jellyfin.accessToken, !token.isEmpty else { return false }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/library/delete?api_key=\(token)") else { return false }
        var body: [String: Any] = [
            "mediaType": item.isSeries ? "tv" : "movie",
            "title": item.name
        ]
        if let tmdb = item.tmdbId {
            body["tmdbId"] = tmdb
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 20
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
            try? await Task.sleep(for: .seconds(1.5))
            await jellyfin.refreshLibrary()
            return true
        } catch {
            return false
        }
    }
}
