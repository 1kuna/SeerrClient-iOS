// DownloadMonitor.swift
// SeerrClient
//
// Polls Seerr for active download queue items (exposed via Radarr/Sonarr),
// resolves TMDB title/poster metadata, powers the live Downloads UI, and
// emits local notifications on download-start and media-available transitions.

import Foundation
import Observation

// MARK: - ActiveDownloadEntry

public struct ActiveDownloadEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let requestID: Int
    public let tmdbID: Int?
    public let mediaType: MediaRequestMediaType
    public let title: String
    public let posterPath: String?
    public let is4K: Bool
    public let item: DownloadingItem
    public let liveProgress: Double?
    public let downloadSpeedBytesPerSec: Double?
    public let accurateETASeconds: Double?
    public let seeders: Int?
    public let leechers: Int?
    public let isStalled: Bool

    public init(
        id: String,
        requestID: Int,
        tmdbID: Int?,
        mediaType: MediaRequestMediaType,
        title: String,
        posterPath: String?,
        is4K: Bool,
        item: DownloadingItem,
        liveProgress: Double? = nil,
        downloadSpeedBytesPerSec: Double? = nil,
        accurateETASeconds: Double? = nil,
        seeders: Int? = nil,
        leechers: Int? = nil,
        isStalled: Bool = false
    ) {
        self.id = id
        self.requestID = requestID
        self.tmdbID = tmdbID
        self.mediaType = mediaType
        self.title = title
        self.posterPath = posterPath
        self.is4K = is4K
        self.item = item
        self.liveProgress = liveProgress
        self.downloadSpeedBytesPerSec = downloadSpeedBytesPerSec
        self.accurateETASeconds = accurateETASeconds
        self.seeders = seeders
        self.leechers = leechers
        self.isStalled = isStalled
    }

    public var effectiveProgress: Double {
        liveProgress ?? item.progress
    }

    public var exactPercentageText: String {
        let pct = effectiveProgress * 100.0
        if pct >= 100 { return "100%" }
        if pct <= 0 { return "0%" }
        return String(format: "%.1f%%", pct)
    }

    public var formattedSpeed: String? {
        guard let speed = downloadSpeedBytesPerSec, speed > 1024 else { return nil }
        let mb = speed / 1_048_576.0
        if mb >= 1.0 {
            return String(format: "%.1f MB/s", mb)
        }
        return String(format: "%.0f KB/s", speed / 1024.0)
    }

    public var formattedAccurateETA: String? {
        if isStalled {
            if let seeders, seeders == 0 {
                return "Stalled · 0 seeds"
            }
            return "Stalled"
        }
        if let seconds = accurateETASeconds, seconds.isFinite, seconds > 0, seconds < 8_640_000 {
            return Self.formatDuration(seconds)
        }
        return item.formattedTimeLeft
    }

    public static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(max(total, 1))s left" }
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m left" : "\(hours)h left"
        }
        return secs > 0 && mins < 10 ? "\(mins)m \(secs)s left" : "\(mins)m left"
    }
}

// MARK: - RecentCompletedEntry

public struct RecentCompletedEntry: Identifiable, Hashable, Sendable {
    public let id: Int
    public let tmdbID: Int?
    public let mediaType: MediaRequestMediaType
    public let title: String
    public let posterPath: String?
    public let is4K: Bool
    public let updatedAt: String?

    public init(
        id: Int,
        tmdbID: Int?,
        mediaType: MediaRequestMediaType,
        title: String,
        posterPath: String?,
        is4K: Bool,
        updatedAt: String?
    ) {
        self.id = id
        self.tmdbID = tmdbID
        self.mediaType = mediaType
        self.title = title
        self.posterPath = posterPath
        self.is4K = is4K
        self.updatedAt = updatedAt
    }
}

struct PendingDownload: Identifiable {
    let id = UUID()
    let title: String
    let mediaType: MediaRequestMediaType
    let tmdbID: Int
    let episode: DownloadingEpisode?
    let expiresAt: Date

    var displayTitle: String {
        episode?.shortCode.map { "\(title) \($0)" } ?? title
    }

    func isWaiting(for activeDownloads: [ActiveDownloadEntry], now: Date) -> Bool {
        expiresAt > now && !activeDownloads.contains { download in
            guard download.mediaType == mediaType else { return false }
            if let activeID = download.tmdbID, activeID != tmdbID { return false }
            guard let episode else {
                return download.tmdbID == tmdbID || Self.normalize(download.title) == Self.normalize(title)
            }
            let release = Self.episodeRelease(download.item.title ?? "")
            let activeEpisode = download.item.episode ?? release?.episode
            guard activeEpisode?.shortCode == episode.shortCode else { return false }
            return download.tmdbID == tmdbID || release?.series == Self.normalize(title)
        }
    }

    static func episodeRelease(_ name: String) -> (series: String, episode: DownloadingEpisode)? {
        let name = name.replacingOccurrences(of: "_", with: " ")
        let pattern = #/(?i)\bS([0-9]{1,2})E([0-9]{1,2})(?![0-9])/#
        guard let match = name.firstMatch(of: pattern.wordBoundaryKind(.simple)) else { return nil }
        let series = name[..<match.range.lowerBound].replacingOccurrences(
            of: #"\s*\((?:19|20)\d{2}\)\W*$"#,
            with: "",
            options: .regularExpression
        )
        return (normalize(series), DownloadingEpisode(
            seasonNumber: Int(match.output.1),
            episodeNumber: Int(match.output.2)
        ))
    }

    private static func normalize(_ title: String) -> String {
        title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

// MARK: - DownloadMonitor

@Observable
@MainActor
public final class DownloadMonitor {

    // MARK: - Public State

    public private(set) var activeDownloads: [ActiveDownloadEntry] = []
    public private(set) var queuedRequests: [MediaRequest] = []
    private(set) var pendingDownloads: [PendingDownload] = []
    public private(set) var recentCompleted: [RecentCompletedEntry] = []
    public private(set) var metadataByTmdbKey: [String: RequestMediaMetadata] = [:]
    public private(set) var isRefreshing: Bool = false
    public private(set) var lastUpdated: Date?
    public private(set) var lastError: String?

    public var activeCount: Int {
        activeDownloads.count
    }

    // MARK: - Private State

    @ObservationIgnored
    private var pollTask: Task<Void, Never>?
    @ObservationIgnored
    private weak var appState: AppState?
    @ObservationIgnored
    private let trackedStatusesKey = "SeerrClient.trackedRequestStatuses"
    @ObservationIgnored
    private let notifiedDownloadStartsKey = "SeerrClient.notifiedDownloadStarts"
    @ObservationIgnored
    private var byteSamples: [String: (downloaded: Double, date: Date, smoothedSpeed: Double)] = [:]
    @ObservationIgnored
    private var seenDownloadingKeys: Set<String> = []

    public init() {}

    // MARK: - Lifecycle

    func attach(appState: AppState) {
        self.appState = appState
        startPollingIfNeeded()
    }

    public func startPollingIfNeeded() {
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                if self.appState?.showMainInterface == true && !JellyfinService.shared.isFullscreenPlaybackActive {
                    await self.refreshNow()
                }
                let intervalSeconds: UInt64 = self.activeDownloads.isEmpty ? 20 : 3
                try? await Task.sleep(for: .seconds(intervalSeconds))
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    @discardableResult
    func registerPendingDownload(
        title: String,
        mediaType: MediaRequestMediaType,
        tmdbID: Int,
        episode: DownloadingEpisode? = nil
    ) -> UUID {
        let now = Date()
        let pending = PendingDownload(
            title: title, mediaType: mediaType, tmdbID: tmdbID,
            episode: episode, expiresAt: now.addingTimeInterval(45)
        )
        if pending.isWaiting(for: activeDownloads, now: now) {
            pendingDownloads.removeAll {
                $0.tmdbID == tmdbID && $0.mediaType == mediaType && $0.episode?.shortCode == episode?.shortCode
            }
            pendingDownloads.append(pending)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(45))
                self?.pendingDownloads.removeAll { $0.id == pending.id }
            }
        }
        return pending.id
    }

    /// Poll shortly after submission while Radarr or Sonarr searches for a release.
    public func burstPollAfterRequest(pendingIDs: Set<UUID>? = nil) {
        let clock = ContinuousClock()
        let start = clock.now
        let previousIDs = Set(activeDownloads.map(\.id))
        Task { @MainActor [weak self] in
            for offset in PlayNowService.requestPollOffsets {
                try? await clock.sleep(until: start + .seconds(offset))
                guard let self, !Task.isCancelled, self.appState?.showMainInterface == true else { return }
                if let pendingIDs, !self.pendingDownloads.contains(where: { pendingIDs.contains($0.id) }) {
                    return
                }
                if await self.refreshNow(), pendingIDs == nil,
                   self.activeDownloads.contains(where: { !previousIDs.contains($0.id) }) {
                    return
                }
            }
        }
    }

    public func reset() {
        activeDownloads = []
        queuedRequests = []
        pendingDownloads = []
        recentCompleted = []
        lastUpdated = nil
        lastError = nil
    }

    // MARK: - Refresh

    @discardableResult
    public func refreshNow() async -> Bool {
        guard !isRefreshing, let client = appState?.apiClient,
              appState?.showMainInterface == true else {
            return false
        }

        isRefreshing = true
        defer { isRefreshing = false }

        let requestRepo = RequestRepository(apiClient: client)
        let detailRepo = MediaDetailRepository(apiClient: client)

        do {
            // Fetch recent requests across all statuses so we see active downloads AND newly available titles.
            let response = try await requestRepo.fetchRequests(filter: .all, skip: 0, take: 40)
            let requests = response.results ?? []

            // Resolve missing metadata concurrently for ALL fetched requests (including Seerr v2 status 7)
            let interesting = requests

            // Fetch live qBittorrent + PlayNow sequential telemetry in parallel
            async let qbitTask = QBittorrentService.shared.fetchTorrents()
            async let playNowTask: Void = PlayNowService.shared.refresh()

            await resolveMetadata(for: interesting, detailRepo: detailRepo)
            let qbitTorrents = await qbitTask
            await playNowTask
            let now = Date()

            // Build live download entries & queued items (deduplicated by externalId/title/episode)
            var newActive: [ActiveDownloadEntry] = []
            var seenDownloadKeys = Set<String>()
            var matchedTorrentHashes = Set<String>()
            var newQueued: [MediaRequest] = []
            var newCompleted: [RecentCompletedEntry] = []
            var seenCompletedTmdbKeys = Set<String>()

            for req in requests {
                let mediaType = req.inferredMediaType ?? .movie
                let tmdbID = req.media?.tmdbId
                let meta = metadata(for: tmdbID, mediaType: mediaType)
                let jellyfinItem = tmdbID.flatMap { JellyfinService.shared.findItem(tmdbId: $0, mediaType: mediaType) }
                let title = meta?.title ?? jellyfinItem?.name ?? RequestPresentation.title(for: req, preferredTitle: nil, explicitType: mediaType)
                let posterPath = meta?.posterPath

                let stdDownloads = req.media?.downloadStatus ?? []
                let fourKDownloads = req.media?.downloadStatus4k ?? []

                for dl in stdDownloads {
                    let dedupeKey = "\(mediaType.rawValue)-\(tmdbID ?? req.id)-\(dl.externalId ?? -1)-\(dl.title ?? "")-\(dl.episode?.shortCode ?? "")"
                    guard seenDownloadKeys.insert(dedupeKey).inserted else { continue }
                    let entryId = "dl-\(dedupeKey)"
                    let telemetry = computeTelemetry(entryId: entryId, item: dl, title: title, torrents: qbitTorrents, now: now)
                    if let h = telemetry.matchedHash { matchedTorrentHashes.insert(h) }
                    newActive.append(ActiveDownloadEntry(
                        id: entryId,
                        requestID: req.id,
                        tmdbID: tmdbID,
                        mediaType: mediaType,
                        title: title,
                        posterPath: posterPath,
                        is4K: req.is4k == true,
                        item: dl,
                        liveProgress: telemetry.progress,
                        downloadSpeedBytesPerSec: telemetry.speed,
                        accurateETASeconds: telemetry.eta,
                        seeders: telemetry.seeders,
                        leechers: telemetry.leechers,
                        isStalled: telemetry.stalled
                    ))
                }
                for dl in fourKDownloads {
                    let dedupeKey = "\(mediaType.rawValue)-\(tmdbID ?? req.id)-\(dl.externalId ?? -1)-\(dl.title ?? "")-\(dl.episode?.shortCode ?? "")"
                    guard seenDownloadKeys.insert(dedupeKey).inserted else { continue }
                    let entryId = "dl-\(dedupeKey)"
                    let telemetry = computeTelemetry(entryId: entryId, item: dl, title: title, torrents: qbitTorrents, now: now)
                    if let h = telemetry.matchedHash { matchedTorrentHashes.insert(h) }
                    newActive.append(ActiveDownloadEntry(
                        id: entryId,
                        requestID: req.id,
                        tmdbID: tmdbID,
                        mediaType: mediaType,
                        title: title,
                        posterPath: posterPath,
                        is4K: true,
                        item: dl,
                        liveProgress: telemetry.progress,
                        downloadSpeedBytesPerSec: telemetry.speed,
                        accurateETASeconds: telemetry.eta,
                        seeders: telemetry.seeders,
                        leechers: telemetry.leechers,
                        isStalled: telemetry.stalled
                    ))
                }

                let mediaStatus = req.media?.status ?? 1
                let alreadyInJellyfin = jellyfinItem != nil
                let tmdbCompositeKey = "\(mediaType.rawValue)-\(tmdbID ?? -1)"
                if !stdDownloads.isEmpty || !fourKDownloads.isEmpty {
                    seenDownloadingKeys.insert("req-\(req.id)")
                    if tmdbID != nil { seenDownloadingKeys.insert(tmdbCompositeKey) }
                }
                let alreadyDownloadedOrImporting = alreadyInJellyfin
                    || PlayNowService.shared.completedTmdbIds.contains(tmdbCompositeKey)
                    || seenDownloadingKeys.contains("req-\(req.id)")
                    || (tmdbID != nil && seenDownloadingKeys.contains(tmdbCompositeKey))

                if stdDownloads.isEmpty && fourKDownloads.isEmpty && req.status == 2 && (mediaStatus == 2 || mediaStatus == 3) && !alreadyDownloadedOrImporting {
                    // Promote immediately from qBittorrent before Seerr's 60s Download Sync catches up!
                    if let liveTorrent = matchActiveQbitTorrent(forTitle: title, torrents: qbitTorrents, excluding: matchedTorrentHashes) {
                        if let h = liveTorrent.hash { matchedTorrentHashes.insert(h) }
                        let size = liveTorrent.size ?? 0
                        let prog = liveTorrent.progress ?? 0
                        let syntheticItem = DownloadingItem(
                            mediaType: mediaType.rawValue,
                            size: size > 0 ? size : nil,
                            sizeLeft: size > 0 ? max(size * (1.0 - prog), 0) : nil,
                            status: liveTorrent.isStalled ? "warning" : "downloading",
                            timeLeft: nil,
                            title: liveTorrent.name ?? title,
                            estimatedCompletionTime: nil,
                            externalId: nil,
                            episode: nil
                        )
                        let eta: Double? = {
                            if let qEta = liveTorrent.eta, qEta > 0, qEta < 8_640_000 { return Double(qEta) }
                            if let sp = liveTorrent.dlspeed, sp > 1024, size > 0 { return max(size * (1.0 - prog), 0) / sp }
                            return nil
                        }()
                        let is4kTorrent = (liveTorrent.name ?? "").lowercased().contains("2160") || (liveTorrent.name ?? "").lowercased().contains("4k") || req.is4k == true
                        newActive.append(ActiveDownloadEntry(
                            id: "qbit-\(liveTorrent.hash ?? String(req.id))",
                            requestID: req.id,
                            tmdbID: tmdbID,
                            mediaType: mediaType,
                            title: title,
                            posterPath: posterPath,
                            is4K: is4kTorrent,
                            item: syntheticItem,
                            liveProgress: prog,
                            downloadSpeedBytesPerSec: liveTorrent.dlspeed,
                            accurateETASeconds: eta,
                            seeders: liveTorrent.numSeeds,
                            leechers: liveTorrent.numLeechs,
                            isStalled: liveTorrent.isStalled
                        ))
                    } else {
                        newQueued.append(req)
                    }
                }

                if mediaStatus == 5 || mediaStatus == 4 || alreadyInJellyfin {
                    let completedKey = "\(mediaType.rawValue)-\(tmdbID ?? req.id)"
                    if seenCompletedTmdbKeys.insert(completedKey).inserted {
                        newCompleted.append(RecentCompletedEntry(
                            id: req.id,
                            tmdbID: tmdbID,
                            mediaType: mediaType,
                            title: title,
                            posterPath: posterPath,
                            is4K: req.is4k == true,
                            updatedAt: req.updatedAt ?? req.createdAt
                        ))
                    }
                }
            }

            newActive = Self.mergePlayNowDownloads(
                newActive, playNowItems: PlayNowService.shared.items, matchedTorrentHashes: matchedTorrentHashes
            )
            activeDownloads = newActive
            pendingDownloads.removeAll { !$0.isWaiting(for: newActive, now: now) }
            queuedRequests = newQueued
            recentCompleted = Array(newCompleted.prefix(12))
            lastUpdated = Date()
            lastError = nil

            evaluateNotifications(requests: requests)
            return true
        } catch {
            lastError = error.localizedDescription
            AppLogger.debug("DownloadMonitor: refresh failed — \(error)")
            return false
        }
    }

    static func mergePlayNowDownloads(
        _ activeDownloads: [ActiveDownloadEntry],
        playNowItems: [PlayNowItem],
        matchedTorrentHashes: Set<String>
    ) -> [ActiveDownloadEntry] {
        var seenHashes = matchedTorrentHashes
        for entry in activeDownloads {
            if let match = PlayNowService.match(
                in: playNowItems, releaseTitle: entry.item.title, mediaTitle: entry.title, size: entry.item.size
            ) {
                seenHashes.insert(match.hash)
            }
        }
        return activeDownloads + playNowItems.compactMap { pn in
            guard seenHashes.insert(pn.hash).inserted else { return nil }
            let episode = PendingDownload.episodeRelease(pn.name)?.episode
            let mediaType: MediaRequestMediaType = episode == nil ? .movie : .tv
            let isFinishing = pn.progress >= 0.999 || pn.state?.lowercased().hasSuffix("up") == true
            return ActiveDownloadEntry(
                id: "pn-\(pn.hash)",
                requestID: 0,
                tmdbID: nil,
                mediaType: mediaType,
                title: PlayNowService.cleanDisplayTitle(pn.displayTitle ?? pn.name),
                posterPath: nil,
                is4K: pn.name.range(of: #"(?i)\b(?:2160p|4k)\b"#, options: .regularExpression) != nil,
                item: DownloadingItem(
                    mediaType: mediaType.rawValue,
                    size: pn.size,
                    sizeLeft: pn.size.map { max($0 * (1 - pn.progress), 0) },
                    status: isFinishing ? "completed" : "downloading",
                    title: pn.name,
                    episode: episode
                ),
                liveProgress: pn.progress,
                downloadSpeedBytesPerSec: isFinishing ? nil : pn.dlspeed,
                accurateETASeconds: isFinishing ? nil : pn.eta.map(Double.init),
                seeders: pn.seeders,
                isStalled: pn.state == "stalledDL"
            )
        }
    }

    public func metadata(for tmdbID: Int?, mediaType: MediaRequestMediaType) -> RequestMediaMetadata? {
        guard let tmdbID else { return nil }
        return metadataByTmdbKey["\(mediaType.rawValue)-\(tmdbID)"]
    }

    /// Returns any active downloads associated with a given TMDB ID and media type.
    public func activeDownloads(for tmdbID: Int, mediaType: MediaRequestMediaType) -> [ActiveDownloadEntry] {
        activeDownloads.filter { $0.tmdbID == tmdbID && $0.mediaType == mediaType }
    }

    // MARK: - Private: Metadata Resolution

    private func resolveMetadata(for requests: [MediaRequest], detailRepo: MediaDetailRepository) async {
        var toFetch: [(key: String, tmdbID: Int, mediaType: MediaRequestMediaType)] = []
        var seen = Set<String>()

        for req in requests {
            guard let tmdbID = req.media?.tmdbId else { continue }
            let mediaType = req.inferredMediaType ?? .movie
            let key = "\(mediaType.rawValue)-\(tmdbID)"
            if metadataByTmdbKey[key] == nil && !seen.contains(key) {
                seen.insert(key)
                toFetch.append((key, tmdbID, mediaType))
            }
        }

        guard !toFetch.isEmpty else { return }

        let fetched: [(String, RequestMediaMetadata)] = await withTaskGroup(
            of: (String, RequestMediaMetadata)?.self,
            returning: [(String, RequestMediaMetadata)].self
        ) { group in
            for item in toFetch.prefix(16) {
                group.addTask {
                    do {
                        switch item.mediaType {
                        case .movie:
                            let movie = try await detailRepo.fetchMovieDetails(movieId: item.tmdbID)
                            let title = movie.title ?? movie.originalTitle ?? "Movie #\(item.tmdbID)"
                            return (item.key, RequestMediaMetadata(title: title, posterPath: movie.posterPath, mediaType: .movie))
                        case .tv:
                            let tv = try await detailRepo.fetchTvDetails(tvId: item.tmdbID)
                            let title = tv.name ?? tv.originalName ?? "TV #\(item.tmdbID)"
                            return (item.key, RequestMediaMetadata(title: title, posterPath: tv.posterPath, mediaType: .tv))
                        }
                    } catch {
                        return nil
                    }
                }
            }

            var results: [(String, RequestMediaMetadata)] = []
            for await result in group {
                if let result { results.append(result) }
            }
            return results
        }

        for (key, meta) in fetched {
            metadataByTmdbKey[key] = meta
        }
    }

    // MARK: - Private: Notification Transition Diffing

    private func evaluateNotifications(requests: [MediaRequest]) {
        var previous = (UserDefaults.standard.dictionary(forKey: trackedStatusesKey) as? [String: Int]) ?? [:]
        var notifiedStarts = Set(UserDefaults.standard.stringArray(forKey: notifiedDownloadStartsKey) ?? [])
        let hadBaseline = !previous.isEmpty

        for req in requests {
            let key = String(req.id)
            let currentMediaStatus = req.media?.status ?? 1
            let mediaType = req.inferredMediaType ?? .movie
            let title = metadata(for: req.media?.tmdbId, mediaType: mediaType)?.title
                ?? RequestPresentation.title(for: req, preferredTitle: nil, explicitType: mediaType)

            let hasActiveDownload = !(req.media?.activeDownloads.isEmpty ?? true)

            if hadBaseline {
                let prevStatus = previous[key]

                // Notify when a download actively begins
                if hasActiveDownload && !notifiedStarts.contains(key) {
                    let quality = req.is4k == true ? "4K" : nil
                    NotificationManager.shared.notifyDownloadStarted(
                        title: title,
                        qualityLabel: quality,
                        requestID: req.id
                    )
                    notifiedStarts.insert(key)
                }

                // Notify when a previously pending/processing item becomes available
                if let prevStatus, prevStatus < 4, (currentMediaStatus == 4 || currentMediaStatus == 5) {
                    NotificationManager.shared.notifyMediaAvailable(
                        title: title,
                        isPartial: currentMediaStatus == 4,
                        requestID: req.id
                    )
                }
            } else if hasActiveDownload {
                // On first launch baseline, don't spam notifications for already-in-progress downloads.
                notifiedStarts.insert(key)
            }

            previous[key] = currentMediaStatus
        }

        // Keep persisted dictionaries tidy
        if previous.count > 120 {
            let activeKeys = Set(requests.map { String($0.id) })
            previous = previous.filter { activeKeys.contains($0.key) }
            notifiedStarts = notifiedStarts.intersection(activeKeys)
        }

        UserDefaults.standard.set(previous, forKey: trackedStatusesKey)
        UserDefaults.standard.set(Array(notifiedStarts), forKey: notifiedDownloadStartsKey)
    }

    // MARK: - Live Telemetry & Rolling ETA

    private struct TelemetryResult {
        var progress: Double?
        var speed: Double?
        var eta: Double?
        var seeders: Int?
        var leechers: Int?
        var stalled: Bool
        var matchedHash: String? = nil
    }

    private func computeTelemetry(
        entryId: String,
        item: DownloadingItem,
        title: String,
        torrents: [QBittorrentTorrent],
        now: Date
    ) -> TelemetryResult {
        // 1. Try direct qBittorrent match first (exact 0.1% progress, real speed, real ETA, seeds)
        if let matched = matchTorrent(item: item, title: title, torrents: torrents) {
            let speed = matched.dlspeed
            let eta: Double? = {
                if let qEta = matched.eta, qEta > 0, qEta < 8_640_000 {
                    return Double(qEta)
                }
                if let speed, speed > 1024, let size = matched.size, let prog = matched.progress {
                    let left = max(size * (1.0 - prog), 0)
                    return left / speed
                }
                return nil
            }()
            return TelemetryResult(
                progress: matched.progress,
                speed: speed,
                eta: eta,
                seeders: matched.numSeeds,
                leechers: matched.numLeechs,
                stalled: matched.isStalled,
                matchedHash: matched.hash
            )
        }

        // 2. Fallback: EWMA rolling byte-rate ETA from observed Seerr/Radarr sizeLeft deltas
        guard let totalSize = item.size, totalSize > 0 else {
            return TelemetryResult(progress: nil, speed: nil, eta: nil, seeders: nil, leechers: nil, stalled: false)
        }
        let sizeLeft = max(item.sizeLeft ?? totalSize, 0)
        let downloaded = max(totalSize - sizeLeft, 0)

        var smoothedSpeed: Double = 0
        if let prev = byteSamples[entryId] {
            let dt = now.timeIntervalSince(prev.date)
            if dt >= 2.0 {
                let deltaBytes = max(downloaded - prev.downloaded, 0)
                let instantSpeed = deltaBytes / dt
                smoothedSpeed = prev.smoothedSpeed > 0
                    ? (0.35 * instantSpeed + 0.65 * prev.smoothedSpeed)
                    : instantSpeed
                byteSamples[entryId] = (downloaded, now, smoothedSpeed)
            } else {
                smoothedSpeed = prev.smoothedSpeed
            }
        } else {
            byteSamples[entryId] = (downloaded, now, 0)
        }

        let estimatedETA: Double? = smoothedSpeed > 1024 ? (sizeLeft / smoothedSpeed) : nil
        return TelemetryResult(
            progress: nil,
            speed: smoothedSpeed > 1024 ? smoothedSpeed : nil,
            eta: estimatedETA,
            seeders: nil,
            leechers: nil,
            stalled: false
        )
    }

    private func matchTorrent(
        item: DownloadingItem,
        title: String,
        torrents: [QBittorrentTorrent]
    ) -> QBittorrentTorrent? {
        guard !torrents.isEmpty else { return nil }
        let releaseNorm = normalizeTitle(item.title ?? "")
        let mediaNorm = normalizeTitle(title)
        let targetSize = item.size ?? 0

        if !releaseNorm.isEmpty,
           let exact = torrents.first(where: { normalizeTitle($0.name ?? "") == releaseNorm }) {
            return exact
        }
        if targetSize > 0,
           let bySize = torrents.first(where: {
               guard let s = $0.size, s > 0 else { return false }
               return abs(s - targetSize) / targetSize < 0.02
           }) {
            return bySize
        }
        if !mediaNorm.isEmpty {
            return torrents.first(where: { normalizeTitle($0.name ?? "").contains(mediaNorm) })
        }
        return nil
    }

    private func matchActiveQbitTorrent(
        forTitle title: String,
        torrents: [QBittorrentTorrent],
        excluding: Set<String>
    ) -> QBittorrentTorrent? {
        let normTitle = normalizeTitle(title)
        guard !normTitle.isEmpty else { return nil }
        return torrents.first { t in
            if let h = t.hash, excluding.contains(h) { return false }
            let prog = t.progress ?? 0
            let state = (t.state ?? "").lowercased()
            let isUploadingOnly = state.hasSuffix("up") || state == "uploading"
            guard prog < 0.999 && !isUploadingOnly else { return false }
            return normalizeTitle(t.name ?? "").contains(normTitle)
        }
    }

    private func normalizeTitle(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

extension DownloadMonitor {
    var groupedDownloads: [GroupedDownload] {
        let sources = activeDownloads.map { entry in
            let item = PlayNowService.shared.match(releaseTitle: entry.item.title, mediaTitle: entry.title, size: entry.item.size)
            let release = entry.item.episode?.shortCode.map { entry.title + " " + $0 } ?? entry.item.title ?? item?.name ?? entry.title
            return GroupedDownload.Source(title: entry.title, release: release,
                tmdbId: entry.tmdbID, isTV: entry.mediaType == .tv, posterPath: entry.posterPath,
                progress: entry.effectiveProgress, item: item)
        }
        return GroupedDownload.group(queues: PlayNowService.shared.tvQueues, sources: sources)
    }
}
