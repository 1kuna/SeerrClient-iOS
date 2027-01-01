// JellyfinAndTelemetryTests.swift
// SeerrClientTests

import XCTest
@testable import SeerrClient

final class JellyfinAndTelemetryTests: XCTestCase {

    @MainActor
    func testSuggestedJellyfinAndQbitURLs() {
        XCTAssertEqual(
            JellyfinService.suggestedJellyfinURL(fromSeerrBaseURL: "http://192.168.0.64:5055"),
            "http://192.168.0.64:8096"
        )
        XCTAssertEqual(
            QBittorrentService.suggestedURL(fromSeerrBaseURL: "http://192.168.0.64:5055"),
            "http://192.168.0.64:8080"
        )
    }

    @MainActor
    func testOptimisticSeriesDeletionSuppressesStaleRefreshAndRestoresOnFailure() async throws {
        let defaults = UserDefaults.standard
        let keys = ["serverURL", "userId", "username", "accessToken", "deviceId"].map { "SeerrClient.jellyfin.\($0)" }
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeletionLibraryURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = JellyfinService(session: session)
        service.isFullscreenPlaybackActive = true
        try await service.signIn(url: "https://library.invalid", username: "viewer", password: "fixture")
        let series = try XCTUnwrap(service.tvShows.first)
        XCTAssertEqual(service.continueWatching.map(\.id), ["episode", "movie"])

        let gate = AsyncStream<Void>.makeStream()
        let deletion = try XCTUnwrap(service.removeFromLibrary(item: series) {
            for await _ in gate.stream { break }
            throw URLError(.cannotConnectToHost)
        })
        XCTAssertTrue(service.tvShows.isEmpty)
        XCTAssertEqual(service.continueWatching.map(\.id), ["movie"])
        XCTAssertEqual(service.movies.map(\.id), ["movie"])

        await service.refreshLibrary()
        XCTAssertTrue(service.tvShows.isEmpty)
        XCTAssertEqual(service.continueWatching.map(\.id), ["movie"])

        gate.continuation.finish()
        await deletion.value
        XCTAssertEqual(service.tvShows.map(\.id), ["series"])
        XCTAssertEqual(service.continueWatching.map(\.id), ["episode", "movie"])
        XCTAssertTrue(service.lastDeleteError?.contains("Couldn’t remove Example Series") == true)

        let retry = try XCTUnwrap(service.removeFromLibrary(item: series) {})
        await retry.value
        XCTAssertTrue(service.tvShows.isEmpty)
        XCTAssertEqual(service.continueWatching.map(\.id), ["movie"])
    }

    func testJellyfinItemMetadataCalculations() {
        let item = JellyfinItem(
            id: "abc123",
            name: "LOTR",
            type: "Movie",
            productionYear: 2001,
            runTimeTicks: 136_980_000_000, // 228.3 min
            providerIds: ["Tmdb": "120"],
            userData: JellyfinUserData(playbackPositionTicks: 6_000_000_000, played: false, playedPercentage: nil),
            mediaSources: [
                JellyfinMediaSource(
                    id: "src1",
                    container: "mkv",
                    size: 11_000_000_000,
                    bitrate: nil,
                    mediaStreams: [
                        JellyfinMediaStream(
                            type: "Video",
                            codec: "hevc",
                            width: 3840,
                            height: 2160,
                            videoRange: "HDR",
                            videoRangeType: "HDR10",
                            channels: nil,
                            language: nil,
                            displayTitle: nil
                        )
                    ]
                )
            ]
        )

        XCTAssertEqual(item.tmdbId, 120)
        XCTAssertEqual(item.resolutionBadge, "4K")
        XCTAssertTrue(item.isHDR)
        XCTAssertEqual(item.durationText, "3h 48m")
        XCTAssertTrue(item.hasResumePosition)
    }

    @MainActor
    func testPlayNowCleanDisplayTitle() {
        XCTAssertEqual(
            PlayNowService.cleanDisplayTitle("The.Iron.Giant.1999.Directors.Cut.REPACK.1080p.BluRay.5.1-LAMA"),
            "The Iron Giant"
        )
        XCTAssertEqual(PlayNowService.cleanDisplayTitle("[Group] The_Iron_Giant.REPACK.1080p"), "The Iron Giant")
        XCTAssertEqual(PlayNowService.cleanDisplayTitle("The Iron Giant"), "The Iron Giant")
        XCTAssertEqual(
            PlayNowService.cleanDisplayTitle("The Odyssey (2026) (2160p UHD BluRay REMUX)"),
            "The Odyssey (2026)"
        )
        XCTAssertEqual(
            PlayNowService.cleanDisplayTitle("The Odyssey (2026) [ -: .1080p WEB-DL"),
            "The Odyssey (2026)"
        )
        XCTAssertEqual(
            PlayNowService.cleanDisplayTitle("Snowfall S01E01 Pilot 1080p DSNP WEB-DL DDP5 1 H 264-Kitsune"),
            "Snowfall S01E01 Pilot"
        )
        XCTAssertEqual(PlayNowService.cleanDisplayTitle("Ant-Man"), "Ant-Man")
        XCTAssertEqual(PlayNowService.cleanDisplayTitle(nil), "Downloading…")
        XCTAssertEqual(PlayNowService.cleanDisplayTitle("  "), "Downloading…")
    }

    @MainActor
    func testPlayNowMergeShowsDirectEpisodesAndDeduplicatesSeerrDownloads() throws {
        let torrents = try JSONDecoder().decode([PlayNowItem].self, from: Data("""
        [
          {"hash":"episode","name":"Snowfall_S01E01_Pilot_1080p","displayTitle":"Snowfall S01E01 Pilot",
           "progress":0.25,"contiguousProgress":0.1,"firstLastReady":false,"readyThreshold":0.2,"readyToStart":false},
          {"hash":"movie","name":"The Odyssey (2026) (2160p UHD BluRay REMUX)","size":200,
           "progress":0.5,"contiguousProgress":0.2,"firstLastReady":false,"readyThreshold":0.2,"readyToStart":false},
          {"hash":"matched-qbit","name":"Other Movie 1080p",
           "progress":0.5,"contiguousProgress":0.2,"firstLastReady":false,"readyThreshold":0.2,"readyToStart":false}
        ]
        """.utf8))
        let seerrMovie = ActiveDownloadEntry(
            id: "seerr-movie", requestID: 1, tmdbID: 2, mediaType: .movie,
            title: "The Odyssey", posterPath: nil, is4K: true,
            item: DownloadingItem(size: 200, title: "Odyssey release")
        )
        let merged = DownloadMonitor.mergePlayNowDownloads(
            [seerrMovie], playNowItems: torrents + [torrents[0]], matchedTorrentHashes: ["matched-qbit"]
        )
        XCTAssertEqual(merged.map(\.id), ["seerr-movie", "pn-episode"])
        let episode = try XCTUnwrap(merged.last)
        XCTAssertEqual(episode.mediaType, .tv)
        XCTAssertEqual(episode.title, "Snowfall S01E01 Pilot")
        XCTAssertEqual(episode.effectiveProgress, 0.25)
        XCTAssertEqual(episode.item.episode?.shortCode, "S01E01")

        let now = Date()
        let pending = PendingDownload(
            title: "Snowfall", mediaType: .tv, tmdbID: 71694,
            episode: DownloadingEpisode(seasonNumber: 1, episodeNumber: 1),
            expiresAt: now.addingTimeInterval(45)
        )
        let otherEpisode = ActiveDownloadEntry(
            id: "other-episode", requestID: 2, tmdbID: 71694, mediaType: .tv,
            title: "Snowfall", posterPath: nil, is4K: false,
            item: DownloadingItem(title: "Snowfall S01E02 1080p")
        )
        XCTAssertTrue(pending.isWaiting(for: [seerrMovie, otherEpisode], now: now))
        XCTAssertFalse(pending.isWaiting(for: merged, now: now))
        XCTAssertFalse(pending.isWaiting(for: [], now: pending.expiresAt))
    }

    func testJellyfinCleanDisplayNameStripsOnlyAMatchingTrailingYear() {
        let matching = JellyfinItem(id: "1", name: "The Iron Giant (1999)", type: "Movie", productionYear: 1999)
        let different = JellyfinItem(id: "2", name: "The Iron Giant (1999)", type: "Movie", productionYear: 2000)
        let unknown = JellyfinItem(id: "3", name: "The Iron Giant (1999)", type: "Movie")
        let internalYear = JellyfinItem(id: "4", name: "The Iron Giant (1999) Cut", type: "Movie", productionYear: 1999)

        XCTAssertEqual(matching.cleanDisplayName, "The Iron Giant")
        XCTAssertEqual(different.cleanDisplayName, different.name)
        XCTAssertEqual(unknown.cleanDisplayName, unknown.name)
        XCTAssertEqual(internalYear.cleanDisplayName, internalYear.name)
    }

    func testAccurateETAFormatting() {
        XCTAssertEqual(ActiveDownloadEntry.formatDuration(42), "42s left")
        XCTAssertEqual(ActiveDownloadEntry.formatDuration(252), "4m 12s left")
        XCTAssertEqual(ActiveDownloadEntry.formatDuration(3900), "1h 5m left")
    }
}


private final class DeletionLibraryURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "library.invalid" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let payload: String
        if url.path == "/Users/AuthenticateByName" {
            payload = #"{"AccessToken":"fixture","User":{"Id":"viewer"}}"#
        } else if url.path.hasSuffix("/Resume") {
            payload = #"{"Items":[{"Id":"episode","Name":"Pilot","Type":"Episode","SeriesId":"series"},{"Id":"movie","Name":"Film","Type":"Movie"}]}"#
        } else if url.query?.contains("IncludeItemTypes=Series") == true {
            payload = #"{"Items":[{"Id":"series","Name":"Example Series","Type":"Series"}]}"#
        } else {
            payload = #"{"Items":[{"Id":"movie","Name":"Film","Type":"Movie"}]}"#
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
