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
        XCTAssertEqual(PlayNowService.cleanDisplayTitle(nil), "Downloading…")
        XCTAssertEqual(PlayNowService.cleanDisplayTitle("  "), "Downloading…")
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
