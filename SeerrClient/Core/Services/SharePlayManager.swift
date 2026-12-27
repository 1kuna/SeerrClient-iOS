// SharePlayManager.swift
// SeerrClient
//
// Apple SharePlay (GroupActivities) integration for synced Watch Together
// playback over FaceTime. Host streams via local LAN or Funnel; guests with
// the app installed stream remotely from the host's Jellyfin Funnel URL using
// a scoped read-only guest playback token.

import Combine
import Foundation
import GroupActivities
import Observation

// MARK: - WatchTogetherActivity

public struct WatchTogetherActivity: GroupActivity, Codable, Sendable, Hashable {
    public static let activityIdentifier = "com.kuna.SeerrClient.watch-together"

    public let itemId: String
    public let mediaSourceId: String
    public let title: String
    public let subtitle: String?
    public let remoteJellyfinURL: String
    public let guestToken: String

    public init(
        itemId: String,
        mediaSourceId: String,
        title: String,
        subtitle: String? = nil,
        remoteJellyfinURL: String,
        guestToken: String
    ) {
        self.itemId = itemId
        self.mediaSourceId = mediaSourceId
        self.title = title
        self.subtitle = subtitle
        self.remoteJellyfinURL = remoteJellyfinURL
        self.guestToken = guestToken
    }

    public var metadata: GroupActivityMetadata {
        var meta = GroupActivityMetadata()
        meta.type = .watchTogether
        meta.title = title
        meta.subtitle = subtitle ?? "Watch Together on SeerrClient"
        meta.supportsContinuationOnTV = true
        return meta
    }
}

// MARK: - SharePlayPlaybackRequest

public struct SharePlayPlaybackRequest: Identifiable {
    public let id = UUID()
    public let activity: WatchTogetherActivity
    public let session: GroupSession<WatchTogetherActivity>
}

// MARK: - SharePlayManager

@Observable
@MainActor
public final class SharePlayManager {

    public static let shared = SharePlayManager()

    // MARK: - Persisted Config

    /// Scoped read-only Jellyfin token for `shareplay-guest` so FaceTime guests can
    /// stream remotely with 1 tap (stored locally in UserDefaults, never hardcoded in git).
    public var guestStreamToken: String {
        didSet { UserDefaults.standard.set(guestStreamToken, forKey: Keys.guestToken) }
    }

    // MARK: - Live State

    public private(set) var isEligibleForGroupSession: Bool = false
    public var activePlaybackRequest: SharePlayPlaybackRequest?
    public var lastError: String?

    @ObservationIgnored
    private let groupStateObserver = GroupStateObserver()
    @ObservationIgnored
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored
    private var sessionListenerTask: Task<Void, Never>?
    @ObservationIgnored
    private var sessionStateCancellable: AnyCancellable?

    private enum Keys {
        static let guestToken = "SeerrClient.shareplay.guestToken"
    }

    public init() {
        self.guestStreamToken = UserDefaults.standard.string(forKey: Keys.guestToken) ?? ""
        self.isEligibleForGroupSession = groupStateObserver.isEligibleForGroupSession

        groupStateObserver.$isEligibleForGroupSession
            .receive(on: DispatchQueue.main)
            .sink { [weak self] eligible in
                self?.isEligibleForGroupSession = eligible
            }
            .store(in: &cancellables)
    }

    // MARK: - Session Listener

    public func startListening() {
        guard sessionListenerTask == nil else { return }
        sessionListenerTask = Task { @MainActor [weak self] in
            for await session in WatchTogetherActivity.sessions() {
                guard let self else { break }
                self.configureSession(session)
            }
        }
    }

    private func configureSession(_ session: GroupSession<WatchTogetherActivity>) {
        sessionStateCancellable?.cancel()
        sessionStateCancellable = session.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                if case .invalidated = state {
                    self?.activePlaybackRequest = nil
                }
            }

        session.join()
        activePlaybackRequest = SharePlayPlaybackRequest(
            activity: session.activity,
            session: session
        )
        AppLogger.info("SharePlayManager: joined Watch Together session for '\(session.activity.title)'")
    }

    // MARK: - Start Watch Together

    public func startWatchTogether(
        item: JellyfinItem,
        jellyfin: JellyfinService,
        routeManager: NetworkRouteManager
    ) async {
        lastError = nil

        let remoteURL = NetworkRouteManager.normalize(routeManager.remoteJellyfinURL)
        guard !remoteURL.isEmpty else {
            lastError = "Configure your Remote Funnel Jellyfin URL in Profile → Away-From-Home Access first."
            return
        }

        let token = guestStreamToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            lastError = "Add your SharePlay Guest Token in Profile → Away-From-Home Access first."
            return
        }

        let subtitle: String? = {
            if let ep = item.episodeCode {
                return "\(ep) · \(item.seriesName ?? "TV")"
            }
            var parts: [String] = []
            if let yr = item.productionYear { parts.append(String(yr)) }
            if let res = item.resolutionBadge { parts.append(res) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()

        let activity = WatchTogetherActivity(
            itemId: item.id,
            mediaSourceId: item.primaryMediaSourceId,
            title: item.seriesName ?? item.name,
            subtitle: subtitle,
            remoteJellyfinURL: remoteURL,
            guestToken: token
        )

        do {
            switch await activity.prepareForActivation() {
            case .activationPreferred:
                _ = try await activity.activate()
            case .activationDisabled:
                lastError = "Start a FaceTime call first to watch together with SharePlay."
            case .cancelled:
                break
            @unknown default:
                break
            }
        } catch {
            lastError = "SharePlay failed: \(error.localizedDescription)"
            AppLogger.warning("SharePlayManager: activation failed — \(error)")
        }
    }

    /// Builds an HLS stream URL for either the host (uses LAN or Funnel via JellyfinService)
    /// or a remote SharePlay guest (uses the activity's Funnel URL + scoped guest token).
    public func streamURL(
        for activity: WatchTogetherActivity,
        jellyfin: JellyfinService,
        playSessionId: String
    ) -> URL? {
        if jellyfin.isConnected {
            let hostItem = JellyfinItem(
                id: activity.itemId,
                name: activity.title,
                type: "Movie",
                mediaSources: [JellyfinMediaSource(id: activity.mediaSourceId, container: nil, size: nil, bitrate: nil, mediaStreams: nil)]
            )
            if let hostURL = jellyfin.hlsStreamURL(for: hostItem, playSessionId: playSessionId) {
                return hostURL
            }
        }

        // Guest remote playback via Tailscale Funnel + scoped read-only guest token
        let base = NetworkRouteManager.normalize(activity.remoteJellyfinURL)
        var components = URLComponents(string: "\(base)/Videos/\(activity.itemId)/master.m3u8")
        components?.queryItems = [
            URLQueryItem(name: "MediaSourceId", value: activity.mediaSourceId),
            URLQueryItem(name: "DeviceId", value: "shareplay-guest-\(playSessionId.prefix(8))"),
            URLQueryItem(name: "api_key", value: activity.guestToken),
            URLQueryItem(name: "PlaySessionId", value: playSessionId),
            URLQueryItem(name: "VideoCodec", value: "hevc,h264"),
            URLQueryItem(name: "AudioCodec", value: "aac,ac3,eac3"),
            URLQueryItem(name: "MaxStreamingBitrate", value: "25000000"),
            URLQueryItem(name: "SegmentContainer", value: "mp4"),
            URLQueryItem(name: "MinSegments", value: "2"),
            URLQueryItem(name: "BreakOnNonKeyFrames", value: "true"),
            URLQueryItem(name: "TranscodingMaxAudioChannels", value: "6")
        ]
        return components?.url
    }

    public func leaveActiveSession() {
        activePlaybackRequest?.session.leave()
        activePlaybackRequest = nil
    }
}
