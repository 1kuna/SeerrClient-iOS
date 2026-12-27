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

    func testAccurateETAFormatting() {
        XCTAssertEqual(ActiveDownloadEntry.formatDuration(42), "42s left")
        XCTAssertEqual(ActiveDownloadEntry.formatDuration(252), "4m 12s left")
        XCTAssertEqual(ActiveDownloadEntry.formatDuration(3900), "1h 5m left")
    }
}
