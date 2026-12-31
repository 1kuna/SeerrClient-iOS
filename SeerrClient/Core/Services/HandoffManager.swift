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

    public func isWatched(tmdbId: Int?) -> Bool {
        guard let tmdbId, tmdbId > 0 else { return false }
        return watchedTmdbIds.contains(tmdbId)
    }

    public func refreshWatchedHistory(
        jellyfin: JellyfinService? = nil,
        routeManager: NetworkRouteManager? = nil
    ) async {
        guard let token = (jellyfin ?? .shared).accessToken, !token.isEmpty else { return }
        let base = PlayNowService.shared.activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/history?api_key=\(token)") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            if let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rawIds = obj["watchedTmdbIds"] as? [Any] {
                var next = Set<Int>()
                for raw in rawIds {
                    if let n = raw as? Int { next.insert(n) }
                    else if let s = raw as? String, let n = Int(s) { next.insert(n) }
                }
                watchedTmdbIds = next
            }
        } catch {}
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
