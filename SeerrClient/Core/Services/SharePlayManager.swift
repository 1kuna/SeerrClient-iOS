// SharePlayManager.swift
// SeerrClient
//
// Zero-setup Apple SharePlay (GroupActivities) integration for synced Watch
// Together over FaceTime. Host streams over LAN or Funnel; guests with the app
// installed join with 1 tap and stream remotely via Funnel automatically—no
// guest login or manual token setup required.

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
    public let streamToken: String
    public let userId: String

    public init(
        itemId: String,
        mediaSourceId: String,
        title: String,
        subtitle: String? = nil,
        remoteJellyfinURL: String,
        streamToken: String,
        userId: String
    ) {
        self.itemId = itemId
        self.mediaSourceId = mediaSourceId
        self.title = title
        self.subtitle = subtitle
        self.remoteJellyfinURL = remoteJellyfinURL
        self.streamToken = streamToken
        self.userId = userId
    }

    public var metadata: GroupActivityMetadata {
        var meta = GroupActivityMetadata()
        meta.type = .watchTogether
        meta.title = title
        meta.subtitle = subtitle ?? "Watch Together"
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

    public init() {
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

    // MARK: - Start Watch Together (Zero Setup!)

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

        guard let token = jellyfin.accessToken, !token.isEmpty,
              let uid = jellyfin.userId, !uid.isEmpty else {
            lastError = "Sign into your Jellyfin Library first to start SharePlay."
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
            streamToken: token,
            userId: uid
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

    public func leaveActiveSession() {
        activePlaybackRequest?.session.leave()
        activePlaybackRequest = nil
    }
}
