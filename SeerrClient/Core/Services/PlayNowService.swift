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

private struct PlayNowStatusResponse: Codable, Sendable {
    let items: [PlayNowItem]
}

// MARK: - PlayNowService

@Observable
@MainActor
public final class PlayNowService {

    public static let shared = PlayNowService()

    public private(set) var items: [PlayNowItem] = []

    @ObservationIgnored
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Derives `http://<lanHost>:8097` on LAN or `https://<funnelHost>:10000` on Remote.
    public func activeBaseURL(routeManager: NetworkRouteManager = .shared) -> String {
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

    public func refresh(jellyfin: JellyfinService = .shared, routeManager: NetworkRouteManager = .shared) async {
        guard let token = jellyfin.accessToken, !token.isEmpty else { return }
        let base = activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/status?api_key=\(token)") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            let decoded = try JSONDecoder().decode(PlayNowStatusResponse.self, from: data)
            items = decoded.items
        } catch {
            // Non-fatal: PlayNow is an enhancement on top of normal downloads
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

    public func streamURL(for item: PlayNowItem, jellyfin: JellyfinService = .shared, routeManager: NetworkRouteManager = .shared) -> URL? {
        guard let path = item.streamPath, let token = jellyfin.accessToken, !token.isEmpty else { return nil }
        let base = activeBaseURL(routeManager: routeManager)
        return URL(string: "\(base)\(path)?api_key=\(token)")
    }

    public func logTelemetry(
        jellyfin: JellyfinService = .shared,
        routeManager: NetworkRouteManager = .shared,
        event: String,
        title: String,
        positionSeconds: Double? = nil,
        extra: [String: Any] = [:]
    ) {
        guard let token = jellyfin.accessToken, !token.isEmpty else { return }
        let base = activeBaseURL(routeManager: routeManager)
        guard let url = URL(string: "\(base)/api/telemetry?api_key=\(token)") else { return }
        #if os(tvOS)
        let platform = "tvOS"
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
}
