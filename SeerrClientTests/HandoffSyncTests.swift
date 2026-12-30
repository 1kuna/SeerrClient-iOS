import XCTest
@testable import SeerrClient

@MainActor
final class HandoffSyncTests: XCTestCase {
    func testLockedWithinToleranceStaysAtNormalRate() {
        let corr = HandoffManager.computeSyncCorrection(
            leaderPosition: 300.15,
            leaderIsPlaying: true,
            localPosition: 300.0,
            localIsPlaying: true
        )
        XCTAssertEqual(corr, .play(seekTo: nil, rate: 1.0))
    }

    func testSmallDriftUsesGentleRateNudge() {
        let behind = HandoffManager.computeSyncCorrection(
            leaderPosition: 301.0,
            leaderIsPlaying: true,
            localPosition: 300.0,
            localIsPlaying: true
        )
        XCTAssertEqual(behind, .play(seekTo: nil, rate: 1.05))

        let ahead = HandoffManager.computeSyncCorrection(
            leaderPosition: 299.2,
            leaderIsPlaying: true,
            localPosition: 300.0,
            localIsPlaying: true
        )
        XCTAssertEqual(ahead, .play(seekTo: nil, rate: 0.95))
    }

    func testLargeJumpIssuesExactSeek() {
        let jump = HandoffManager.computeSyncCorrection(
            leaderPosition: 450.5,
            leaderIsPlaying: true,
            localPosition: 300.0,
            localIsPlaying: true
        )
        XCTAssertEqual(jump, .play(seekTo: 450.5, rate: 1.0))
    }

    func testLeaderPausePausesAndAlignsWhenDrifted() {
        let pausedWithSeek = HandoffManager.computeSyncCorrection(
            leaderPosition: 300.0,
            leaderIsPlaying: false,
            localPosition: 301.1,
            localIsPlaying: true
        )
        XCTAssertEqual(pausedWithSeek, .pause(seekTo: 300.0))

        let pausedAlreadyAligned = HandoffManager.computeSyncCorrection(
            leaderPosition: 300.0,
            leaderIsPlaying: false,
            localPosition: 300.2,
            localIsPlaying: false
        )
        XCTAssertEqual(pausedAlreadyAligned, .pause(seekTo: nil))
    }
}
