// DownloadModelsTests.swift
// SeerrClientTests
//
// Unit tests for DownloadingItem progress/ETA calculations, MediaInfo download
// decoding, and QualityResolutionPreset profile matching (4K Compact 5-15GB).

@testable import SeerrClient
import XCTest

final class DownloadModelsTests: XCTestCase {

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    func test_downloadingItem_calculatesProgressAndETA() throws {
        let json = """
        {
            "mediaType": "movie",
            "size": 10000000000,
            "sizeLeft": 2500000000,
            "status": "downloading",
            "timeLeft": "00:14:32",
            "title": "Dune.Part.Two.2024.2160p.WEB-DL.H265",
            "externalId": 42
        }
        """.data(using: .utf8)!

        let item = try decoder.decode(DownloadingItem.self, from: json)
        XCTAssertEqual(item.progress, 0.75, accuracy: 0.001)
        XCTAssertEqual(item.percentageText, "75%")
        XCTAssertEqual(item.friendlyStatus, "Downloading")
        XCTAssertEqual(item.formattedTimeLeft, "14m left")
        XCTAssertNotNil(item.formattedSizeProgress)
    }

    func test_downloadingItem_decodesEpisodeShortCode() throws {
        let json = """
        {
            "mediaType": "tv",
            "size": 4000000000,
            "sizeLeft": 0,
            "status": "importing",
            "timeLeft": "00:00:00",
            "episode": {
                "id": 9,
                "name": "Pilot",
                "seasonNumber": 1,
                "episodeNumber": 3
            }
        }
        """.data(using: .utf8)!

        let item = try decoder.decode(DownloadingItem.self, from: json)
        XCTAssertEqual(item.progress, 1.0, accuracy: 0.001)
        XCTAssertEqual(item.episode?.shortCode, "S01E03")
        XCTAssertEqual(item.friendlyStatus, "Importing")
    }

    func test_mediaInfo_combinesStandardAnd4KDownloads() {
        let std = DownloadingItem(size: 1000, sizeLeft: 500, status: "downloading", externalId: 1)
        let uhd = DownloadingItem(size: 1000, sizeLeft: 0, status: "importing", externalId: 2)
        let info = MediaInfo(
            id: 1,
            tmdbId: 603,
            tvdbId: nil,
            status: 3,
            seasons: nil,
            requests: nil,
            createdAt: nil,
            updatedAt: nil,
            watchlisted: nil,
            downloadStatus: [std],
            downloadStatus4k: [uhd]
        )

        XCTAssertEqual(info.activeDownloads.count, 2)
        XCTAssertEqual(info.aggregateDownloadProgress ?? 0, 0.75, accuracy: 0.001)
    }

    func test_qualityPreset_matches4KCompactAnd1080p() {
        let profiles = [
            ServiceProfile(id: 1, name: "Any"),
            ServiceProfile(id: 4, name: "HD-1080p"),
            ServiceProfile(id: 5, name: "Ultra-HD"),
            ServiceProfile(id: 7, name: "4K Compact (5-15GB)")
        ]

        XCTAssertEqual(QualityResolutionPreset.fourKCompact.matchingProfile(in: profiles)?.id, 7)
        XCTAssertEqual(QualityResolutionPreset.hd1080p.matchingProfile(in: profiles)?.id, 4)
        XCTAssertEqual(QualityResolutionPreset.fourKFull.matchingProfile(in: profiles)?.id, 5)
        XCTAssertNil(QualityResolutionPreset.serverDefault.matchingProfile(in: profiles))
    }
}
