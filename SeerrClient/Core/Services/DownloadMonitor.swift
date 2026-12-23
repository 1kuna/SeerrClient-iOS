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

    public init(
        id: String,
        requestID: Int,
        tmdbID: Int?,
        mediaType: MediaRequestMediaType,
        title: String,
        posterPath: String?,
        is4K: Bool,
        item: DownloadingItem
    ) {
        self.id = id
        self.requestID = requestID
        self.tmdbID = tmdbID
        self.mediaType = mediaType
        self.title = title
        self.posterPath = posterPath
        self.is4K = is4K
        self.item = item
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

// MARK: - DownloadMonitor

@Observable
@MainActor
public final class DownloadMonitor {

    // MARK: - Public State

    public private(set) var activeDownloads: [ActiveDownloadEntry] = []
    public private(set) var queuedRequests: [MediaRequest] = []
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

    public init() {}

    // MARK: - Lifecycle

    public func attach(appState: AppState) {
        self.appState = appState
        startPollingIfNeeded()
    }

    public func startPollingIfNeeded() {
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                if self.appState?.showMainInterface == true {
                    await self.refreshNow()
                }
                let intervalSeconds: UInt64 = self.activeDownloads.isEmpty ? 30 : 8
                try? await Task.sleep(for: .seconds(intervalSeconds))
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func reset() {
        activeDownloads = []
        queuedRequests = []
        recentCompleted = []
        lastUpdated = nil
        lastError = nil
    }

    // MARK: - Refresh

    @discardableResult
    public func refreshNow() async -> Bool {
        guard let client = appState?.apiClient,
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

            // Resolve missing metadata concurrently for requests that have active downloads,
            // are processing, or are recently available.
            let interesting = requests.filter { req in
                let status = req.media?.status ?? 1
                let hasDownloads = !(req.media?.activeDownloads.isEmpty ?? true)
                return hasDownloads || status == 2 || status == 3 || status == 4 || status == 5
            }

            await resolveMetadata(for: interesting, detailRepo: detailRepo)

            // Build live download entries & queued items
            var newActive: [ActiveDownloadEntry] = []
            var newQueued: [MediaRequest] = []
            var newCompleted: [RecentCompletedEntry] = []

            for req in requests {
                let mediaType = req.inferredMediaType ?? .movie
                let tmdbID = req.media?.tmdbId
                let meta = metadata(for: tmdbID, mediaType: mediaType)
                let title = meta?.title ?? RequestPresentation.title(for: req, preferredTitle: nil, explicitType: mediaType)
                let posterPath = meta?.posterPath

                let stdDownloads = req.media?.downloadStatus ?? []
                let fourKDownloads = req.media?.downloadStatus4k ?? []

                for dl in stdDownloads {
                    newActive.append(ActiveDownloadEntry(
                        id: "req-\(req.id)-std-\(dl.id)",
                        requestID: req.id,
                        tmdbID: tmdbID,
                        mediaType: mediaType,
                        title: title,
                        posterPath: posterPath,
                        is4K: req.is4k == true,
                        item: dl
                    ))
                }
                for dl in fourKDownloads {
                    newActive.append(ActiveDownloadEntry(
                        id: "req-\(req.id)-4k-\(dl.id)",
                        requestID: req.id,
                        tmdbID: tmdbID,
                        mediaType: mediaType,
                        title: title,
                        posterPath: posterPath,
                        is4K: true,
                        item: dl
                    ))
                }

                let mediaStatus = req.media?.status ?? 1
                if stdDownloads.isEmpty && fourKDownloads.isEmpty && req.status == 2 && (mediaStatus == 2 || mediaStatus == 3) {
                    newQueued.append(req)
                }

                if mediaStatus == 5 || mediaStatus == 4 {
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

            activeDownloads = newActive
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
}
