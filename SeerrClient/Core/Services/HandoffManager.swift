import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

public enum SyncCorrection: Equatable, Sendable {
    case pause(seekTo: Double?)
    case play(seekTo: Double?, rate: Float)
}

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
    public private(set) var watchedTmdbIds: Set<Int> = []
    private(set) var ratings: [String: CineraRatingTier] = [:]
    private var ratingsURL: URL?
    private var ratingWrites: [String: UUID] = [:]
    @ObservationIgnored private var ratingRevision = 0
    @ObservationIgnored private var historyRequestID = UUID()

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

    public static func computeSyncCorrection(
        leaderPosition: Double,
        leaderIsPlaying: Bool,
        localPosition: Double,
        localIsPlaying: Bool
    ) -> SyncCorrection {
        guard leaderPosition.isFinite, localPosition.isFinite else {
            return leaderIsPlaying ? .play(seekTo: nil, rate: 1.0) : .pause(seekTo: nil)
        }
        if !leaderIsPlaying {
            let needsSeek = abs(localPosition - leaderPosition) > 0.45
            return .pause(seekTo: needsSeek ? max(0, leaderPosition) : nil)
        }
        let drift = leaderPosition - localPosition
        if !localIsPlaying {
            let needsSeek = abs(drift) > 0.5
            return .play(seekTo: needsSeek ? max(0, leaderPosition) : nil, rate: 1.0)
        }
        if abs(drift) > 1.8 {
            return .play(seekTo: max(0, leaderPosition), rate: 1.0)
        }
        if abs(drift) >= 0.30 {
            return .play(seekTo: nil, rate: drift > 0 ? 1.05 : 0.95)
        }
        return .play(seekTo: nil, rate: 1.0)
    }

    public func fetchActiveSession(
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil
    ) async -> (session: HandoffSession?, rttSeconds: Double)? {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return nil }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/handoff/current?api_key=\(token)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3
        let start = Date()
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let rtt = max(0, Date().timeIntervalSince(start))
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let decoded = try JSONDecoder().decode(HandoffCurrentResponse.self, from: data)
            if let active = decoded.active, active.deviceId != myDeviceId, !active.itemId.isEmpty {
                return (active, rtt)
            }
            return (nil, rtt)
        } catch {
            return nil
        }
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
        force: Bool = false,
        tmdbId: Int? = nil,
        playSessionId: String? = nil,
        completionOnly: Bool = false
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
        if let tmdbId { body["tmdbId"] = tmdbId }
        if let playSessionId { body["playSessionId"] = playSessionId }
        if completionOnly { body["completionOnly"] = true }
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

    public func isWatched(tmdbId: Int?) -> Bool {
        guard let tmdbId, tmdbId > 0 else { return false }
        return watchedTmdbIds.contains(tmdbId)
    }

    public func refreshWatchedHistory(
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil
    ) async {
        let jellyfin = jellyfin ?? .shared
        let client = CineraServerClient.shared
        guard let url = client.gatewayURL(path: "/api/history", jellyfin: jellyfin, routeManager: routeManager) else { return }
        selectRatingScope(url)
        let requestID = UUID()
        historyRequestID = requestID
        let revision = ratingRevision
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled, historyRequestID == requestID,
                  client.gatewayURL(path: "/api/history", jellyfin: jellyfin, routeManager: routeManager) == url,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            let history = try JSONDecoder().decode(CineraHistory.self, from: data)
            if let watched = history.watchedTmdbIds { watchedTmdbIds = watched }
            if ratingRevision == revision, ratingWrites.isEmpty {
                ratings = history.ratings
            }
        } catch {}
    }

    func refreshRatings(jellyfin: JellyfinService, routeManager: NetworkRouteManager? = nil) async {
        await refreshWatchedHistory(jellyfin: jellyfin, routeManager: routeManager)
    }

    func rating(mediaType: String, tmdbId: Int) -> CineraRatingTier? {
        guard let ratingsURL, ratingsURL == CineraServerClient.shared.gatewayURL(path: "/api/history", jellyfin: .shared) else {
            return nil
        }
        return ratings["\(mediaType)-\(tmdbId)"]
    }

    func isSavingRating(mediaType: String, tmdbId: Int) -> Bool {
        ratingWrites["\(mediaType)-\(tmdbId)"] != nil
    }

    func setRating(tmdbId: Int, mediaType: String, title: String, tier: CineraRatingTier?,
                   jellyfin: JellyfinService, routeManager: NetworkRouteManager? = nil,
                   toggle: Bool = true) async -> Bool {
        let client = CineraServerClient.shared
        guard tmdbId > 0, mediaType == "movie" || mediaType == "tv",
              let historyURL = client.gatewayURL(path: "/api/history", jellyfin: jellyfin, routeManager: routeManager),
              let url = client.gatewayURL(path: "/api/history/rating", jellyfin: jellyfin, routeManager: routeManager) else {
            return false
        }
        selectRatingScope(historyURL)
        let key = "\(mediaType)-\(tmdbId)"
        guard ratingWrites[key] == nil else { return false }
        let previous = ratings[key]
        if !toggle && previous == tier { return true }
        let writeID = UUID()
        ratingWrites[key] = writeID
        ratingRevision += 1
        let next = previous == tier ? nil : tier
        ratings[key] = next
        if next != nil {
            client.removeRecommendedItem(mediaType: mediaType, tmdbId: tmdbId)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let saved: Bool
        do {
            request.httpBody = try JSONEncoder().encode(
                CineraRatingUpdate(tmdbId: tmdbId, mediaType: mediaType, title: title, tier: next)
            )
            let (data, response) = try await URLSession.shared.data(for: request)
            saved = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } == true
                && (try? JSONDecoder().decode(RatingResponse.self, from: data).ok) == true
        } catch {
            saved = false
        }

        if ratingWrites[key] == writeID {
            ratingWrites[key] = nil
            ratingRevision += 1
            if !saved { ratings[key] = previous }
        }
        if saved, client.gatewayURL(path: "/api/history", jellyfin: jellyfin, routeManager: routeManager) == historyURL {
            Task { await client.refreshRecommendations(jellyfin: jellyfin) }
        }
        return saved
    }

    private struct RatingResponse: Decodable {
        let ok: Bool
    }

    private func selectRatingScope(_ url: URL) {
        guard ratingsURL != url else { return }
        ratingsURL = url
        ratings = [:]
        ratingWrites = [:]
        ratingRevision += 1
    }

    public func setWatched(
        tmdbId: Int,
        mediaType: String,
        title: String,
        watched: Bool,
        itemId: String? = nil,
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil
    ) async -> Bool {
        let jellyfin = jellyfin ?? .shared
        guard let token = jellyfin.accessToken, !token.isEmpty else { return false }
        if watched {
            watchedTmdbIds.insert(tmdbId)
        } else {
            watchedTmdbIds.remove(tmdbId)
        }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/history/watched?api_key=\(token)") else { return false }
        var body: [String: Any] = [
            "tmdbId": tmdbId,
            "mediaType": mediaType,
            "title": title,
            "watched": watched,
        ]
        if let itemId, !itemId.isEmpty { body["itemId"] = itemId }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
            return true
        } catch {
            return false
        }
    }

    func removeFromLibrary(item: JellyfinItem, jellyfin: JellyfinService, routeManager: NetworkRouteManager) {
        jellyfin.removeFromLibrary(item: item) {
            guard let url = CineraServerClient.shared.gatewayURL(
                path: "/api/library/delete", jellyfin: jellyfin, routeManager: routeManager
            ) else { throw URLError(.userAuthenticationRequired) }

            struct DeletionResult: Decodable {
                let ok: Bool
                struct Effects: Decodable { let arrError: String? }
                let deleted: Effects?
            }

            var body: [String: Any] = ["mediaType": item.isSeries ? "tv" : "movie", "title": item.name]
            if let tmdb = item.tmdbId { body["tmdbId"] = tmdb }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 60
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if !(200..<300).contains(http.statusCode) {
                let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
                throw LibraryDeletionError(message: message ?? "Server returned HTTP \(http.statusCode).")
            }
            let result = try JSONDecoder().decode(DeletionResult.self, from: data)
            if !result.ok || result.deleted?.arrError != nil {
                throw LibraryDeletionError(message: result.deleted?.arrError ?? "The server could not remove this title.")
            }
        }
    }
}

private struct LibraryDeletionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
