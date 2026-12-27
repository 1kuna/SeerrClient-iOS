// NetworkRouteManager.swift
// SeerrClient
//
// Automatically switches Seerr and Jellyfin between Home LAN and Tailscale Funnel
// HTTPS based on reachability + live NWPathMonitor network transitions.

import Foundation
import Network
import Observation

// MARK: - ConnectionRoute

public enum ConnectionRoute: String, Sendable {
    case checking = "Checking…"
    case lan = "Home LAN"
    case remote = "Remote (Funnel)"

    public var systemImage: String {
        switch self {
        case .checking: return "antenna.radiowaves.left.and.right"
        case .lan: return "wifi"
        case .remote: return "globe"
        }
    }
}

// MARK: - NetworkRouteManager

@Observable
@MainActor
public final class NetworkRouteManager {

    public static let shared = NetworkRouteManager()

    // MARK: - Persisted Settings

    public var autoSwitchEnabled: Bool {
        didSet { UserDefaults.standard.set(autoSwitchEnabled, forKey: Keys.autoSwitchEnabled) }
    }

    public var localSeerrURL: String {
        didSet { UserDefaults.standard.set(localSeerrURL, forKey: Keys.localSeerrURL) }
    }

    public var remoteSeerrURL: String {
        didSet { UserDefaults.standard.set(remoteSeerrURL, forKey: Keys.remoteSeerrURL) }
    }

    public var localJellyfinURL: String {
        didSet { UserDefaults.standard.set(localJellyfinURL, forKey: Keys.localJellyfinURL) }
    }

    public var remoteJellyfinURL: String {
        didSet { UserDefaults.standard.set(remoteJellyfinURL, forKey: Keys.remoteJellyfinURL) }
    }

    // MARK: - Live State

    public private(set) var activeRoute: ConnectionRoute = .lan
    public private(set) var activeSeerrURL: String = ""
    public private(set) var activeJellyfinURL: String = ""
    public private(set) var lastCheckedAt: Date?

    // MARK: - Private

    @ObservationIgnored
    private var pathMonitor: NWPathMonitor?
    @ObservationIgnored
    private let monitorQueue = DispatchQueue(label: "com.kuna.SeerrClient.networkRouteMonitor")
#if !os(tvOS)
    @ObservationIgnored
    private weak var appState: AppState?
#endif
    @ObservationIgnored
    private weak var jellyfin: JellyfinService?
    @ObservationIgnored
    private var resolveTask: Task<Void, Never>?
    @ObservationIgnored
    private var lastPathSummary: String = ""

    private enum Keys {
        static let autoSwitchEnabled = "SeerrClient.route.autoSwitchEnabled"
        static let localSeerrURL = "SeerrClient.route.localSeerrURL"
        static let remoteSeerrURL = "SeerrClient.route.remoteSeerrURL"
        static let localJellyfinURL = "SeerrClient.route.localJellyfinURL"
        static let remoteJellyfinURL = "SeerrClient.route.remoteJellyfinURL"
    }

    public init() {
        let d = UserDefaults.standard
        if d.object(forKey: Keys.autoSwitchEnabled) == nil {
            self.autoSwitchEnabled = true
        } else {
            self.autoSwitchEnabled = d.bool(forKey: Keys.autoSwitchEnabled)
        }
        self.localSeerrURL = d.string(forKey: Keys.localSeerrURL) ?? "http://192.168.0.64:5055"
        self.remoteSeerrURL = d.string(forKey: Keys.remoteSeerrURL) ?? "https://z-home-media.tail82cb7a.ts.net"
        self.localJellyfinURL = d.string(forKey: Keys.localJellyfinURL) ?? "http://192.168.0.64:8096"
        self.remoteJellyfinURL = d.string(forKey: Keys.remoteJellyfinURL) ?? "https://z-home-media.tail82cb7a.ts.net:8443"
    }

    // MARK: - Lifecycle

#if !os(tvOS)
    func attach(appState: AppState, jellyfin: JellyfinService) {
        self.appState = appState
        self.jellyfin = jellyfin
        if let base = appState.activeServer?.baseURL, !base.isEmpty,
           !base.contains(".ts.net"), localSeerrURL.isEmpty {
            localSeerrURL = base
        }
        startMonitoringIfNeeded()
        scheduleResolve()
    }
#else
    public func attach(jellyfin: JellyfinService) {
        self.jellyfin = jellyfin
        startMonitoringIfNeeded()
        scheduleResolve()
    }
#endif

    public func startMonitoringIfNeeded() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let summary = "\(path.status)-\(path.usesInterfaceType(.wifi))-\(path.usesInterfaceType(.cellular))"
            Task { @MainActor [weak self] in
                guard let self else { return }
                if summary != self.lastPathSummary {
                    self.lastPathSummary = summary
                    self.scheduleResolve()
                }
            }
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor
    }

    public func scheduleResolve() {
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            await self?.resolveBestRoute()
        }
    }

    // MARK: - Route Resolution

    @discardableResult
    public func resolveBestRoute() async -> ConnectionRoute {
        let lanSeerr = Self.normalize(localSeerrURL)
        let remSeerr = Self.normalize(remoteSeerrURL)
        let lanJf = Self.normalize(localJellyfinURL)
        let remJf = Self.normalize(remoteJellyfinURL)

        guard autoSwitchEnabled, !remSeerr.isEmpty else {
            await applyRoute(.lan, seerrURL: lanSeerr, jellyfinURL: lanJf)
            return .lan
        }

        activeRoute = .checking

        // Fast 1.2s LAN probe: if home Wi-Fi reaches the NAS directly, stay on LAN.
        if !lanSeerr.isEmpty, await Self.probeReachable(baseURL: lanSeerr, path: "/api/v1/status", timeout: 1.2) {
            await applyRoute(.lan, seerrURL: lanSeerr, jellyfinURL: lanJf)
            return .lan
        }

        // Otherwise switch seamlessly to Tailscale Funnel HTTPS.
        await applyRoute(.remote, seerrURL: remSeerr, jellyfinURL: remJf)
        return .remote
    }

    private func applyRoute(_ route: ConnectionRoute, seerrURL: String, jellyfinURL: String) async {
        activeRoute = route
        activeSeerrURL = seerrURL
        activeJellyfinURL = jellyfinURL
        lastCheckedAt = Date()

#if !os(tvOS)
        if !seerrURL.isEmpty, let client = appState?.apiClient {
            await client.updateBaseURL(seerrURL)
        }
#endif
        if !jellyfinURL.isEmpty {
            jellyfin?.activeBaseURLOverride = jellyfinURL
        }
        AppLogger.info("NetworkRouteManager: active route = \(route.rawValue) (Seerr: \(seerrURL), Jellyfin: \(jellyfinURL))")
    }

    // MARK: - Helpers

    public static func normalize(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if !trimmed.isEmpty && !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }

    private static func probeReachable(baseURL: String, path: String, timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: "\(baseURL)\(path)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        do {
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return false }
            return (200..<500).contains(http.statusCode)
        } catch {
            return false
        }
    }
}
