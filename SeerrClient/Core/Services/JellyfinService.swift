// JellyfinService.swift
// SeerrClient
//
// Observable Jellyfin client that powers the in-app Library tab, Continue Watching,
// native HLS video playback (with automatic HEVC/H.264 remux + QuickSync transcode),
// and playback position sync.

import AVFoundation
import Foundation
import Observation
import VideoToolbox

// MARK: - JellyfinService

@Observable
@MainActor
public final class JellyfinService {
    nonisolated static let hevcVideoRanges = "SDR|HDR10|HDR10Plus|HLG|DOVI|DOVIWithHDR10|DOVIWithHDR10Plus|DOVIWithHLG|DOVIWithSDR|DOVIWithEL|DOVIWithELHDR10Plus"

    public static let shared = JellyfinService()

    // MARK: - Persisted Config

    public var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: Keys.serverURL) }
    }

    /// Runtime override injected by `NetworkRouteManager` (LAN <-> Tailscale Funnel).
    public var activeBaseURLOverride: String?

    public private(set) var username: String? {
        didSet { UserDefaults.standard.set(username, forKey: Keys.username) }
    }

    public private(set) var userId: String? {
        didSet { UserDefaults.standard.set(userId, forKey: Keys.userId) }
    }

    public private(set) var accessToken: String? {
        didSet { UserDefaults.standard.set(accessToken, forKey: Keys.accessToken) }
    }

    /// True while fullscreen video playback is active — pauses all background polling
    /// (Handoff, Downloads, Library) so the radio sleeps and ProMotion drops to 24Hz.
    @ObservationIgnored
    public var isFullscreenPlaybackActive: Bool = false

    /// Automatically adapts streaming intensity on iOS when Low Power Mode is on
    /// or the device gets warm, keeping the phone cool without manual toggles.
    public var shouldUseLowPowerProfile: Bool {
#if os(iOS)
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            return true
        }
        let thermal = ProcessInfo.processInfo.thermalState
        return thermal == .serious || thermal == .critical
#else
        return false
#endif
    }

    // MARK: - Live Library State

    public private(set) var continueWatching: [JellyfinItem] = []
    @ObservationIgnored private var removingResumeIDs: Set<String> = []
    @ObservationIgnored private var resumeRevision = 0
    @ObservationIgnored private var libraryRevision = 0
    @ObservationIgnored private var pendingDeletionIds: [String: Date] = [:]
    var lastDeleteError: String?
    public private(set) var movies: [JellyfinItem] = []
    public private(set) var tvShows: [JellyfinItem] = []
    public private(set) var isLoading: Bool = false
    public private(set) var isAuthenticating: Bool = false
    public private(set) var lastError: String?
    public private(set) var lastSyncedAt: Date?

    public var isConnected: Bool {
        !normalizedBaseURL.isEmpty && !(userId ?? "").isEmpty && !(accessToken ?? "").isEmpty
    }

    public var normalizedBaseURL: String {
        let raw = (activeBaseURLOverride?.isEmpty == false) ? activeBaseURLOverride! : serverURL
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if !trimmed.isEmpty && !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }

    // MARK: - Private

    @ObservationIgnored
    private let session: URLSession
    @ObservationIgnored
    private let deviceId: String

    public struct PrewarmedPlayback {
        public let url: URL
        public let playSessionId: String
        public let authHeader: String
        public let isDirectPlay: Bool
        public let asset: AVURLAsset?
        public let cachedAt: Date
    }

    @ObservationIgnored
    private var prewarmedPlayback: [String: PrewarmedPlayback] = [:]
    @ObservationIgnored
    private var prewarmInFlight: Set<String> = []

    private enum Keys {
        static let serverURL = "SeerrClient.jellyfin.serverURL"
        static let username = "SeerrClient.jellyfin.username"
        static let userId = "SeerrClient.jellyfin.userId"
        static let accessToken = "SeerrClient.jellyfin.accessToken"
        static let deviceId = "SeerrClient.jellyfin.deviceId"
    }

    public init(session: URLSession = .shared) {
        self.session = session
        let defaults = UserDefaults.standard
        self.serverURL = defaults.string(forKey: Keys.serverURL) ?? ""
        self.username = defaults.string(forKey: Keys.username)
        self.userId = defaults.string(forKey: Keys.userId)
        self.accessToken = defaults.string(forKey: Keys.accessToken)
        if let savedDevice = defaults.string(forKey: Keys.deviceId), !savedDevice.isEmpty {
            self.deviceId = savedDevice
        } else {
            let newId = UUID().uuidString
            defaults.set(newId, forKey: Keys.deviceId)
            self.deviceId = newId
        }
    }

    // MARK: - Default URL Derivation

    /// Derives `http://<host>:8096` from a Seerr server URL when no custom Jellyfin URL is configured.
    public static func suggestedJellyfinURL(fromSeerrBaseURL seerrURL: String?) -> String {
        guard let seerrURL,
              var components = URLComponents(string: seerrURL),
              components.host != nil else {
            return ""
        }
        components.port = 8096
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.string ?? ""
    }

    public func prefillServerURLIfNeeded(fromSeerrBaseURL seerrURL: String?) {
        guard serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let suggested = Self.suggestedJellyfinURL(fromSeerrBaseURL: seerrURL)
        if !suggested.isEmpty {
            serverURL = suggested
        }
    }

    // MARK: - Authentication

    public func signIn(url: String, username: String, password: String) async throws {
        isAuthenticating = true
        lastError = nil
        defer { isAuthenticating = false }

        serverURL = url
        // Honor the explicit URL entered at sign-in instead of a stale auto-route override
        activeBaseURLOverride = nil
        guard let endpoint = URL(string: "\(normalizedBaseURL)/Users/AuthenticateByName") else {
            throw JellyfinError.invalidURL
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorizationHeader(token: nil), forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        let body: [String: String] = ["Username": username, "Pw": password]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JellyfinError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw JellyfinError.httpStatus(http.statusCode)
        }

        let auth = try JSONDecoder().decode(JellyfinAuthResponse.self, from: data)
        self.userId = auth.user.id
        self.username = auth.user.name ?? username
        self.accessToken = auth.accessToken

        await refreshLibrary()
    }

    public func signOut() {
        userId = nil
        accessToken = nil
        resumeRevision += 1
        removingResumeIDs.removeAll()
        libraryRevision += 1
        isLoading = false
        pendingDeletionIds.removeAll()
        lastDeleteError = nil
        continueWatching = []
        movies = []
        tvShows = []
        lastSyncedAt = nil
        lastError = nil
    }

    // MARK: - Library Queries

    public func refreshLibrary() async {
        guard isConnected, let uid = userId else { return }
        let revision = resumeRevision
        libraryRevision += 1
        let request = libraryRevision
        let token = accessToken
        isLoading = true
        defer { if request == libraryRevision { isLoading = false } }

        do {
            async let resumeTask = fetchItems(
                path: "/Users/\(uid)/Items/Resume",
                query: [
                    URLQueryItem(name: "Limit", value: "12"),
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "MediaTypes", value: "Video"),
                    URLQueryItem(name: "Fields", value: "Overview,MediaSources,ProviderIds,UserData")
                ]
            )
            async let moviesTask = fetchItems(
                path: "/Users/\(uid)/Items",
                query: [
                    URLQueryItem(name: "IncludeItemTypes", value: "Movie"),
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "SortBy", value: "DateCreated,SortName"),
                    URLQueryItem(name: "SortOrder", value: "Descending"),
                    URLQueryItem(name: "Fields", value: "Overview,MediaSources,ProviderIds,UserData")
                ]
            )
            async let showsTask = fetchItems(
                path: "/Users/\(uid)/Items",
                query: [
                    URLQueryItem(name: "IncludeItemTypes", value: "Series"),
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "SortBy", value: "DateCreated,SortName"),
                    URLQueryItem(name: "SortOrder", value: "Descending"),
                    URLQueryItem(name: "Fields", value: "Overview,ProviderIds,UserData")
                ]
            )

            let (resumeItems, movieItems, showItems) = try await (resumeTask, moviesTask, showsTask)
            guard accessToken == token, request == libraryRevision else { return }
            let now = Date()
            pendingDeletionIds = pendingDeletionIds.filter { $0.value > now }
            if resumeRevision == revision {
                continueWatching = resumeItems.filter { isVisibleInLibrary($0) && !removingResumeIDs.contains($0.id) }
            }
            movies = movieItems.filter(isVisibleInLibrary)
            tvShows = showItems.filter(isVisibleInLibrary)
            lastSyncedAt = Date()
            lastError = nil
            // Silently pre-warm the #1 Continue Watching movie so tapping it starts in <500ms
            if !isFullscreenPlaybackActive, let top = continueWatching.first, !top.isSeries {
                prewarmPlayback(for: top)
            }
        } catch {
            guard request == libraryRevision else { return }
            lastError = error.localizedDescription
            AppLogger.warning("JellyfinService: refreshLibrary failed — \(error)")
        }
    }

    private func isVisibleInLibrary(_ item: JellyfinItem) -> Bool {
        pendingDeletionIds[item.id] == nil && item.seriesId.flatMap { pendingDeletionIds[$0] } == nil
    }

    @discardableResult
    func removeFromLibrary(
        item: JellyfinItem,
        delete: @escaping @MainActor () async throws -> Void
    ) -> Task<Void, Never>? {
        guard pendingDeletionIds[item.id] == nil else { return nil }
        let token = accessToken
        lastDeleteError = nil
        pendingDeletionIds[item.id] = .distantFuture
        func hide(_ rows: inout [JellyfinItem]) -> [(offset: Int, element: JellyfinItem)] {
            let removed = rows.enumerated().filter { $0.element.id == item.id || $0.element.seriesId == item.id }
            rows.removeAll { $0.id == item.id || $0.seriesId == item.id }
            return removed
        }
        let removedMovies = hide(&movies)
        let removedShows = hide(&tvShows)
        let removedResume = hide(&continueWatching)

        func restore(_ removed: [(offset: Int, element: JellyfinItem)], in rows: inout [JellyfinItem]) {
            for (index, row) in removed where !rows.contains(where: { $0.id == row.id }) {
                rows.insert(row, at: min(index, rows.endIndex))
            }
        }

        return Task {
            do {
                try await delete()
                guard accessToken == token, pendingDeletionIds[item.id] != nil else { return }
                pendingDeletionIds[item.id] = Date().addingTimeInterval(15)
            } catch {
                guard accessToken == token, pendingDeletionIds.removeValue(forKey: item.id) != nil else { return }
                restore(removedMovies, in: &movies)
                restore(removedShows, in: &tvShows)
                restore(removedResume.filter { isVisibleInLibrary($0.element) && !removingResumeIDs.contains($0.element.id) },
                        in: &continueWatching)
                lastDeleteError = "Couldn’t remove \(item.cleanDisplayName). \(error.localizedDescription)"
            }
            await refreshLibrary()
        }
    }

    func libraryDetailItem(for item: JellyfinItem) -> JellyfinItem? {
        guard item.isEpisode else { return item }
        return tvShows.first { $0.id == item.seriesId }
    }

    func ratingIdentity(for item: JellyfinItem) -> (tmdbId: Int, mediaType: String, displayTitle: String)? {
        guard let detail = libraryDetailItem(for: item), let tmdbId = detail.tmdbId, tmdbId > 0,
              detail.isSeries || detail.type == "Movie" else { return nil }
        return (tmdbId, detail.isSeries ? "tv" : "movie", detail.cleanDisplayName)
    }

    func removeResumeItem(_ item: JellyfinItem, reset: () async throws -> Void) async throws {
        guard let token = accessToken, let index = continueWatching.firstIndex(where: { $0.id == item.id }),
              removingResumeIDs.insert(item.id).inserted else { return }
        resumeRevision += 1
        continueWatching.remove(at: index)

        do {
            try await reset()
        } catch {
            if accessToken == token {
                resumeRevision += 1
                removingResumeIDs.remove(item.id)
                if isVisibleInLibrary(item) {
                    continueWatching.insert(item, at: min(index, continueWatching.endIndex))
                }
            }
            throw error
        }

        guard accessToken == token else { return }
        resumeRevision += 1
        removingResumeIDs.remove(item.id)
        prewarmedPlayback.removeValue(forKey: item.id)
        Task { await refreshLibrary() }
    }

    func resetResumePosition(itemID: String) async throws {
        guard let uid = userId, let token = accessToken,
              let user = uid.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let item = itemID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw JellyfinError.invalidURL
        }
        let paths = ["/Users/\(user)/Items/\(item)/UserData", "/UserItems/\(item)/UserData?userId=\(user)"]
        for (index, path) in paths.enumerated() {
            guard let url = URL(string: normalizedBaseURL + path) else { throw JellyfinError.invalidURL }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 5
            request.setValue(authorizationHeader(token: token), forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(#"{"PlaybackPositionTicks":0,"Played":false}"#.utf8)
            let (_, response) = try await session.data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw JellyfinError.invalidResponse }
            if (200..<300).contains(status) { return }
            if index == 0 && [404, 405, 501].contains(status) { continue }
            throw JellyfinError.httpStatus(status)
        }
    }

    public func fetchSeasons(seriesId: String) async throws -> [JellyfinItem] {
        guard let uid = userId else { return [] }
        return try await fetchItems(
            path: "/Shows/\(seriesId)/Seasons",
            query: [
                URLQueryItem(name: "UserId", value: uid),
                URLQueryItem(name: "Fields", value: "UserData")
            ]
        )
    }

    public func fetchEpisodes(seriesId: String, seasonId: String? = nil) async throws -> [JellyfinItem] {
        guard let uid = userId else { return [] }
        var query = [
            URLQueryItem(name: "UserId", value: uid),
            URLQueryItem(name: "Fields", value: "Overview,MediaSources,UserData,Chapters")
        ]
        if let seasonId {
            query.append(URLQueryItem(name: "SeasonId", value: seasonId))
        }
        return try await fetchItems(path: "/Shows/\(seriesId)/Episodes", query: query)
    }

    public func triggerLibraryScan() async {
        guard isConnected,
              let url = URL(string: "\(normalizedBaseURL)/Library/Refresh") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(authorizationHeader(token: accessToken), forHTTPHeaderField: "Authorization")
        _ = try? await session.data(for: req)
        try? await Task.sleep(for: .seconds(1.5))
        await refreshLibrary()
    }

#if os(iOS)
    /// Looks up a Jellyfin movie or series matching a TMDB ID so detail views can show "Watch Now".
    public func findItem(tmdbId: Int, mediaType: MediaRequestMediaType) -> JellyfinItem? {
        switch mediaType {
        case .movie:
            return movies.first { $0.tmdbId == tmdbId }
        case .tv:
            return tvShows.first { $0.tmdbId == tmdbId }
        }
    }
#endif

    // MARK: - Image & Stream URL Builders

    public func primaryImageURL(for itemId: String, maxWidth: Int = 400, tag: String? = nil) -> URL? {
        guard !normalizedBaseURL.isEmpty else { return nil }
        let tagParam = tag.map { "&tag=\($0)" } ?? ""
        return URL(string: "\(normalizedBaseURL)/Items/\(itemId)/Images/Primary?maxWidth=\(maxWidth)&quality=90\(tagParam)")
    }

    public func backdropImageURL(for itemId: String, maxWidth: Int = 1200, tag: String? = nil) -> URL? {
        guard !normalizedBaseURL.isEmpty else { return nil }
        let tagParam = tag.map { "&tag=\($0)" } ?? ""
        return URL(string: "\(normalizedBaseURL)/Items/\(itemId)/Images/Backdrop?maxWidth=\(maxWidth)&quality=85\(tagParam)")
    }

    /// Calls Jellyfin's official `POST /Items/{id}/PlaybackInfo` endpoint with an iOS/tvOS
    /// `DeviceProfile` to obtain an authenticated, AVPlayer-ready HLS `TranscodingUrl`
    /// (with automatic HEVC/H.264 remux, HDR PQ preservation, and QuickSync transcoding).
    public func resolvePlayback(
        itemId: String,
        mediaSourceId: String,
        overrideBaseURL: String? = nil,
        overrideToken: String? = nil,
        overrideUserId: String? = nil
    ) async throws -> (url: URL, playSessionId: String, authHeader: String) {
        let base = overrideBaseURL.map { NetworkRouteManager.normalize($0) } ?? normalizedBaseURL
        let token = overrideToken ?? accessToken ?? ""
        let uid = overrideUserId ?? userId ?? ""
        guard !base.isEmpty, !token.isEmpty else {
            throw JellyfinError.invalidURL
        }

        let auth = authorizationHeader(token: token)
        guard let infoURL = URL(string: "\(base)/Items/\(itemId)/PlaybackInfo") else {
            throw JellyfinError.invalidURL
        }

        let isRemote = base.contains(".ts.net")
        let eco = shouldUseLowPowerProfile
        let maxBitrate = eco ? 12_000_000 : (isRemote ? 35_000_000 : 120_000_000)

        // Only advertise AV1 Direct Play on chips with hardware AV1 decode (A17 Pro / M3+)
        // so older devices never melt their CPU running software AV1 decoding.
        var directVideoCodecs = "hevc,h264"
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) {
            directVideoCodecs += ",av1"
        }

        var body: [String: Any] = [
            "MaxStreamingBitrate": maxBitrate,
            "AutoOpenLiveStream": true,
            "MediaSourceId": mediaSourceId,
            "SubtitleStreamIndex": -1,
            "DeviceProfile": [
                "MaxStreamingBitrate": maxBitrate,
                "DirectPlayProfiles": [
                    [
                        "Container": "mp4,m4v,mov",
                        "Type": "Video",
                        "VideoCodec": directVideoCodecs,
                        "AudioCodec": "aac,ac3,eac3,alac,flac"
                    ]
                ],
                "TranscodingProfiles": [
                    [
                        "Container": "mp4",
                        "Type": "Video",
                        "AudioCodec": "aac,ac3,eac3",
                        "VideoCodec": "hevc,h264",
                        "Context": "Streaming",
                        "Protocol": "hls",
                        "MaxAudioChannels": "2",
                        "MinSegments": 1,
                        "BreakOnNonKeyFrames": false,
                        "CopyTimestamps": true
                    ]
                ],
                "SubtitleProfiles": [
                    ["Format": "tx3g", "Method": "Embed"],
                    ["Format": "mov_text", "Method": "Embed"],
                    ["Format": "vtt", "Method": "External"],
                    ["Format": "srt", "Method": "External"],
                    ["Format": "ass", "Method": "External"],
                    ["Format": "ssa", "Method": "External"],
                    ["Format": "subrip", "Method": "External"]
                ],
                "CodecProfiles": [
                    [
                        "Type": "Video",
                        "Codec": "hevc",
                        "Conditions": [
                            ["Condition": "EqualsAny", "Property": "VideoProfile", "Value": "main|main 10", "IsRequired": false],
                            ["Condition": "LessThanEqual", "Property": "VideoLevel", "Value": "153", "IsRequired": false],
                            ["Condition": "LessThanEqual", "Property": "VideoBitDepth", "Value": "10", "IsRequired": false],
                            ["Condition": "EqualsAny", "Property": "VideoRangeType", "Value": Self.hevcVideoRanges, "IsRequired": false]
                        ]
                    ],
                    [
                        "Type": "Video",
                        "Codec": "h264",
                        "Conditions": [
                            ["Condition": "LessThanEqual", "Property": "VideoLevel", "Value": "52", "IsRequired": false]
                        ]
                    ],
                    [
                        "Type": "VideoAudio",
                        "Codec": "aac,ac3,eac3",
                        "Conditions": [
                            ["Condition": "LessThanEqual", "Property": "AudioChannels", "Value": "6", "IsRequired": false]
                        ]
                    ]
                ]
            ]
        ]
        if !uid.isEmpty {
            body["UserId"] = uid
        }

        var req = URLRequest(url: infoURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw JellyfinError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw JellyfinError.httpStatus(http.statusCode)
        }

        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let playSessionId = (json["PlaySessionId"] as? String) ?? UUID().uuidString
        let sources = (json["MediaSources"] as? [[String: Any]]) ?? []
        let source = sources.first(where: { ($0["Id"] as? String) == mediaSourceId }) ?? sources.first

        if let transcodingPath = source?["TranscodingUrl"] as? String, !transcodingPath.isEmpty {
            let full = transcodingPath.hasPrefix("http") ? transcodingPath : "\(base)\(transcodingPath)"
            if let url = URL(string: full) {
                return (url, playSessionId, auth)
            }
        }

        if let supportsDirect = source?["SupportsDirectPlay"] as? Bool, supportsDirect,
           let directURL = URL(string: "\(base)/Videos/\(itemId)/stream?Static=true&MediaSourceId=\(mediaSourceId)&ApiKey=\(token)") {
            return (directURL, playSessionId, auth)
        }

        // Fallback HLS URL using capital `ApiKey`
        guard let fallback = hlsStreamURL(
            itemId: itemId,
            mediaSourceId: mediaSourceId,
            baseURL: base,
            token: token,
            playSessionId: playSessionId
        ) else {
            throw JellyfinError.invalidURL
        }
        return (fallback, playSessionId, auth)
    }

    /// Pre-resolves `PlaybackInfo` and pre-loads the MP4 `moov` header into an `AVURLAsset`
    /// in the background so tapping Play or Switch starts in <500ms.
    public func prewarmPlayback(for item: JellyfinItem) {
        guard !item.isSeries else { return }
        prewarmPlayback(itemId: item.id, mediaSourceId: item.primaryMediaSourceId)
    }

    public func prewarmPlayback(itemId: String, mediaSourceId: String) {
        guard isConnected, !isFullscreenPlaybackActive else { return }
        if let existing = prewarmedPlayback[itemId], Date().timeIntervalSince(existing.cachedAt) < 180 {
            return
        }
        guard prewarmInFlight.insert(itemId).inserted else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.prewarmInFlight.remove(itemId) }
            do {
                let resolved = try await self.resolvePlayback(itemId: itemId, mediaSourceId: mediaSourceId)
                let isDirect = resolved.url.absoluteString.contains("Static=true")
                var warmAsset: AVURLAsset? = nil
                if isDirect {
                    let asset = AVURLAsset(url: resolved.url)
                    // Pre-fetch only the faststart MP4 moov atom (tiny ~200KB header, 0 transcode)
                    _ = try? await asset.load(.duration, .isPlayable)
                    warmAsset = asset
                }
                self.prewarmedPlayback[itemId] = PrewarmedPlayback(
                    url: resolved.url,
                    playSessionId: resolved.playSessionId,
                    authHeader: resolved.authHeader,
                    isDirectPlay: isDirect,
                    asset: warmAsset,
                    cachedAt: Date()
                )
            } catch {}
        }
    }

    public func consumePrewarmedPlayback(itemId: String) -> PrewarmedPlayback? {
        guard let cached = prewarmedPlayback.removeValue(forKey: itemId),
              Date().timeIntervalSince(cached.cachedAt) < 180 else {
            return nil
        }
        return cached
    }

    public struct ExternalSubtitleTrack: Identifiable, Hashable, Sendable {
        public let id: Int
        public let title: String
        public let language: String?
        public let vttURL: URL
    }

    public func externalSubtitleTracks(
        for item: JellyfinItem,
        overrideBaseURL: String? = nil,
        overrideToken: String? = nil
    ) -> [ExternalSubtitleTrack] {
        let base = overrideBaseURL.map { NetworkRouteManager.normalize($0) } ?? normalizedBaseURL
        let token = overrideToken ?? accessToken ?? ""
        guard !base.isEmpty, !token.isEmpty else { return [] }
        let sourceId = item.primaryMediaSourceId
        return item.textSubtitleStreams.compactMap { s in
            guard let idx = s.index else { return nil }
            guard let url = URL(string: "\(base)/Videos/\(item.id)/\(sourceId)/Subtitles/\(idx)/0/Stream.vtt?api_key=\(token)") else {
                return nil
            }
            let title = s.displayTitle ?? s.language?.uppercased() ?? "Track \(idx)"
            return ExternalSubtitleTrack(id: idx, title: title, language: s.language, vttURL: url)
        }
    }

    public func hlsStreamURL(for item: JellyfinItem, playSessionId: String = UUID().uuidString) -> URL? {
        guard !normalizedBaseURL.isEmpty, let token = accessToken else { return nil }
        return hlsStreamURL(
            itemId: item.id,
            mediaSourceId: item.primaryMediaSourceId,
            baseURL: normalizedBaseURL,
            token: token,
            playSessionId: playSessionId
        )
    }

    private func hlsStreamURL(
        itemId: String,
        mediaSourceId: String,
        baseURL: String,
        token: String,
        playSessionId: String
    ) -> URL? {
        var components = URLComponents(string: "\(baseURL)/videos/\(itemId)/master.m3u8")
        components?.queryItems = [
            URLQueryItem(name: "MediaSourceId", value: mediaSourceId),
            URLQueryItem(name: "DeviceId", value: deviceId),
            URLQueryItem(name: "ApiKey", value: token),
            URLQueryItem(name: "PlaySessionId", value: playSessionId),
            URLQueryItem(name: "VideoCodec", value: "hevc,h264"),
            URLQueryItem(name: "AudioCodec", value: "aac,ac3,eac3"),
            URLQueryItem(name: "MaxStreamingBitrate", value: "40000000"),
            URLQueryItem(name: "SegmentContainer", value: "mp4"),
            URLQueryItem(name: "MinSegments", value: "2"),
            URLQueryItem(name: "BreakOnNonKeyFrames", value: "true"),
            URLQueryItem(name: "TranscodingMaxAudioChannels", value: "6")
        ]
        return components?.url
    }

    // MARK: - Playback Progress Reporting

    public func reportPlaybackStart(itemId: String, mediaSourceId: String, playSessionId: String) async {
        await postPlaybackEvent(
            path: "/Sessions/Playing",
            body: [
                "ItemId": itemId,
                "MediaSourceId": mediaSourceId,
                "PlaySessionId": playSessionId,
                "CanSeek": true,
                "PlayMethod": "Transcode"
            ]
        )
    }

    public func reportPlaybackProgress(
        itemId: String,
        mediaSourceId: String,
        playSessionId: String,
        positionSeconds: Double,
        isPaused: Bool
    ) async {
        let ticks = Int64(max(positionSeconds, 0) * 10_000_000.0)
        await postPlaybackEvent(
            path: "/Sessions/Playing/Progress",
            body: [
                "ItemId": itemId,
                "MediaSourceId": mediaSourceId,
                "PlaySessionId": playSessionId,
                "PositionTicks": ticks,
                "IsPaused": isPaused
            ]
        )
    }

    public func reportPlaybackStopped(
        itemId: String,
        mediaSourceId: String,
        playSessionId: String,
        positionSeconds: Double,
        preserveEncoding: Bool = false
    ) async {
        let ticks = Int64(max(positionSeconds, 0) * 10_000_000.0)
        await postPlaybackEvent(
            path: "/Sessions/Playing/Stopped",
            body: [
                "ItemId": itemId,
                "MediaSourceId": mediaSourceId,
                "PlaySessionId": playSessionId,
                "PositionTicks": ticks
            ]
        )
        // Immediately stop any active server FFmpeg transcode unless another device is reusing the hot stream
        if !preserveEncoding,
           let token = accessToken, !token.isEmpty,
           var comps = URLComponents(string: "\(normalizedBaseURL)/Videos/ActiveEncodings") {
            comps.queryItems = [
                URLQueryItem(name: "DeviceId", value: deviceId),
                URLQueryItem(name: "PlaySessionId", value: playSessionId)
            ]
            if let url = comps.url {
                var req = URLRequest(url: url)
                req.httpMethod = "DELETE"
                req.setValue(authorizationHeader(token: token), forHTTPHeaderField: "Authorization")
                req.timeoutInterval = 5
                _ = try? await session.data(for: req)
            }
        }
    }

    // MARK: - Private Networking

    private func fetchItems(path: String, query: [URLQueryItem]) async throws -> [JellyfinItem] {
        guard var components = URLComponents(string: "\(normalizedBaseURL)\(path)") else {
            throw JellyfinError.invalidURL
        }
        components.queryItems = query
        guard let url = components.url else { throw JellyfinError.invalidURL }

        var req = URLRequest(url: url)
        req.setValue(authorizationHeader(token: accessToken), forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw JellyfinError.httpStatus(http.statusCode) }

        return try JSONDecoder().decode(JellyfinItemsResponse.self, from: data).items
    }

    private func postPlaybackEvent(path: String, body: [String: Any]) async {
        guard isConnected,
              let url = URL(string: "\(normalizedBaseURL)\(path)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(authorizationHeader(token: accessToken), forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await session.data(for: req)
    }

    public func authorizationHeader(token: String?) -> String {
        var header = "MediaBrowser Client=\"SeerrClient\", Device=\"iPhone\", DeviceId=\"\(deviceId)\", Version=\"1.1.0\""
        if let token, !token.isEmpty {
            header += ", Token=\"\(token)\""
        }
        return header
    }
}

// MARK: - JellyfinError

public enum JellyfinError: LocalizedError {
    case invalidURL
    case invalidResponse
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Jellyfin server URL."
        case .invalidResponse: return "Unexpected response from Jellyfin."
        case .httpStatus(401): return "Invalid Jellyfin username or password."
        case .httpStatus(let code): return "Jellyfin returned HTTP \(code)."
        }
    }
}
