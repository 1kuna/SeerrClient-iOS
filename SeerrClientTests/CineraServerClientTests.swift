import XCTest
@testable import SeerrClient

final class CineraServerClientTests: XCTestCase {
    func testRecommendationsDecodeCurrentAndExpandedGatewayItems() throws {
        let response = Data("""
            {
              "shelves": [
                {"title": "Top Picks For You", "items": [
                  {"tmdbId": 42, "mediaType": "movie", "title": "Example Movie",
                   "posterPath": "/movie.jpg", "backdropPath": null, "overview": "Overview",
                   "releaseDate": "2024-01-10", "voteAverage": 8.5}
                ]},
                {"title": "Because You Watched Example Movie", "items": [
                  {"tmdbId": 42, "mediaType": "tv", "title": "Example Series",
                   "posterPath": null, "year": "2023", "genres": ["Drama"]}
                ]}
              ],
              "profile": {"genres": {"Drama": 1.5}}
            }
            """.utf8)

        let recommendations = try JSONDecoder().decode(CineraRecommendations.self, from: response)
        XCTAssertEqual(recommendations.shelves.map(\.title), ["Top Picks For You", "Because You Watched Example Movie"])
        let movie = try XCTUnwrap(recommendations.shelves.first?.items.first)
        XCTAssertEqual(movie.discoverItem.effectiveTmdbId, 42)
        XCTAssertTrue(movie.discoverItem.isMovie)
        XCTAssertEqual(movie.posterPath, "/movie.jpg")
        XCTAssertEqual(movie.displayDate, "2024-01-10")
        XCTAssertEqual(movie.voteAverage, 8.5)
        let show = try XCTUnwrap(recommendations.shelves.last?.items.first)
        XCTAssertTrue(show.discoverItem.isTv)
        XCTAssertEqual(show.discoverItem.year, "2023")
        XCTAssertNil(show.backdropPath)
    }

    func testImportResultDecodesCountsForEachProvider() throws {
        for provider in CineraImportProvider.allCases {
            let response = Data("""
                {"ok": true, "id": 1, "source": "\(provider.rawValue)", "createdAt": "2026-12-01T00:00:00Z",
                 "imported": 12, "skipped": 2}
                """.utf8)
            let result = try JSONDecoder().decode(CineraImportResult.self, from: response)
            XCTAssertTrue(result.ok)
            XCTAssertEqual(result.imported, 12)
            XCTAssertEqual(result.skipped, 2)
        }
    }
}
