import XCTest
import UIKit

@MainActor
final class PlaybackTapUITests: XCTestCase {
    func testHiddenCenterTapRevealsControlsInPortrait() throws {
        try assertHiddenCenterTapRevealsControls(orientation: .portrait)
    }

    func testHiddenCenterTapRevealsControlsInLandscape() throws {
        try assertHiddenCenterTapRevealsControls(orientation: .landscapeLeft)
    }

    private func assertHiddenCenterTapRevealsControls(orientation: UIDeviceOrientation) throws {
        continueAfterFailure = false
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "PlaybackFixture", withExtension: "mp4"))
        let app = XCUIApplication()
        app.launchEnvironment["CINERA_UI_TEST_CLIP"] = try Data(contentsOf: fixture).base64EncodedString()
        XCUIDevice.shared.orientation = orientation
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()

        let openFixture = app.buttons["Open playback fixture"]
        XCTAssertTrue(openFixture.waitForExistence(timeout: 15))
        openFixture.tap()

        let pause = app.buttons["Pause"]
        let play = app.buttons["Play"]
        let video = app.otherElements["Video"]
        XCTAssertTrue(video.waitForExistence(timeout: 15))

        // Establish that the video is playing before waiting for the controls to fade.
        if !pause.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        XCTAssertTrue(pause.waitForNonExistence(timeout: 10))

        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 2), "The hidden center tap should reveal Pause while playback continues.")

        center.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 2), "The visible center tap should pause playback.")
    }
}
