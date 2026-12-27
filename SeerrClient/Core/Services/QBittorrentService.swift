// QBittorrentService.swift
// SeerrClient
//
// Optional lightweight qBittorrent WebUI client (auto-derived as http://<host>:8080)
// that enriches DownloadMonitor with exact 0.1% progress, live MB/s speed,
// accurate ETA, and connected seed/peer counts.

import Foundation
import Observation

// MARK: - QBittorrentTorrent

public struct QBittorrentTorrent: Codable, Sendable, Hashable {
    public let hash: String?
    public let name: String?
    public let size: Double?
    public let progress: Double?
    public let dlspeed: Double?
    public let eta: Int?
    public let numSeeds: Int?
    public let numComplete: Int?
    public let numLeechs: Int?
    public let state: String?

    enum CodingKeys: String, CodingKey {
        case hash
        case name
        case size
        case progress
        case dlspeed
        case eta
        case numSeeds = "num_seeds"
        case numComplete = "num_complete"
        case numLeechs = "num_leechs"
        case state
    }

    public var isStalled: Bool {
        let s = (state ?? "").lowercased()
        return s.contains("stalleddl") || s == "metadl" || (dlspeed ?? 0) <= 0 && (progress ?? 0) < 0.999 && s.contains("dl")
    }
}

// MARK: - QBittorrentService

@Observable
@MainActor
public final class QBittorrentService {

    public static let shared = QBittorrentService()

    public var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Keys.enabled) }
    }

    public var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: Keys.serverURL) }
    }

    public var username: String {
        didSet { UserDefaults.standard.set(username, forKey: Keys.username) }
    }

    public var password: String {
        didSet { UserDefaults.standard.set(password, forKey: Keys.password) }
    }

    public private(set) var isConnected: Bool = false
    public private(set) var lastError: String?

    @ObservationIgnored
    private let session: URLSession
    @ObservationIgnored
    private var sidCookie: String?

    private enum Keys {
        static let enabled = "SeerrClient.qbit.enabled"
        static let serverURL = "SeerrClient.qbit.serverURL"
        static let username = "SeerrClient.qbit.username"
        static let password = "SeerrClient.qbit.password"
    }

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        self.session = URLSession(configuration: config)

        let d = UserDefaults.standard
        self.enabled = d.bool(forKey: Keys.enabled)
        self.serverURL = d.string(forKey: Keys.serverURL) ?? ""
        self.username = d.string(forKey: Keys.username) ?? "admin"
        self.password = d.string(forKey: Keys.password) ?? ""
    }

    public var normalizedBaseURL: String {
        var trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if !trimmed.isEmpty && !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }

    public static func suggestedURL(fromSeerrBaseURL seerrURL: String?) -> String {
        guard let seerrURL,
              var components = URLComponents(string: seerrURL),
              components.host != nil else {
            return ""
        }
        components.port = 8080
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.string ?? ""
    }

    public func prefillIfNeeded(fromSeerrBaseURL seerrURL: String?) {
        guard serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let suggested = Self.suggestedURL(fromSeerrBaseURL: seerrURL)
        if !suggested.isEmpty {
            serverURL = suggested
        }
    }

    /// Fetches all active torrents from qBittorrent (authenticating automatically if needed).
    public func fetchTorrents() async -> [QBittorrentTorrent] {
        guard enabled, !normalizedBaseURL.isEmpty, !password.isEmpty else { return [] }

        if let list = try? await queryTorrents() {
            isConnected = true
            lastError = nil
            return list
        }

        // Re-authenticate once and retry
        guard await authenticate() else { return [] }
        if let list = try? await queryTorrents() {
            isConnected = true
            lastError = nil
            return list
        }
        return []
    }

    @discardableResult
    public func testConnection() async -> Bool {
        let ok = await authenticate()
        isConnected = ok
        return ok
    }

    private func authenticate() async -> Bool {
        guard let url = URL(string: "\(normalizedBaseURL)/api/v2/auth/login") else {
            lastError = "Invalid qBittorrent URL"
            return false
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8
        let encodedUser = username.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? username
        let encodedPass = password.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? password
        req.httpBody = "username=\(encodedUser)&password=\(encodedPass)".data(using: .utf8)

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                lastError = "Login failed"
                return false
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            if body.lowercased().contains("fails") {
                lastError = "Invalid username or password"
                return false
            }
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private func queryTorrents() async throws -> [QBittorrentTorrent] {
        guard let url = URL(string: "\(normalizedBaseURL)/api/v2/torrents/info") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw URLError(.userAuthenticationRequired)
        }
        return try JSONDecoder().decode([QBittorrentTorrent].self, from: data)
    }
}
