//
//  MediaPlayerUITests.swift
//  MediaPlayerUITests
//
//  Created by Andrey Pantyuhin on 31.05.2026.
//

import XCTest

final class MediaPlayerUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

#if os(iOS)
    @MainActor
    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor
    func testSonoraIsAccessibleBeforeConnectingMusic() {
        let app = XCUIApplication()
        app.launch()
        let login = app.buttons["Sign in to Sonora"]
        XCTAssertTrue(login.waitForExistence(timeout: 10))
        XCTAssertTrue(login.isEnabled)
        XCTAssertTrue(app.buttons["Connect Music Library"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Clavis ID'")).firstMatch.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "Sign in to Sonora").count, 1)
        XCTAssertGreaterThanOrEqual(login.frame.height, 44)
        XCTAssertFalse(app.buttons["Open player"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        capture("welcome")
    }
    @MainActor
    func testSonoraDemoAlbumAndPlayer() {
        let app = XCUIApplication()
        app.launch()
        let demo = app.buttons["Try Offline Demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 6))
        demo.tap()
        let album = app.buttons["Soundcheck"]
        XCTAssertTrue(album.waitForExistence(timeout: 6))
        capture("library")
        album.tap()
        let play = app.buttons["Play Album"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Download Album"].exists)
        XCTAssertFalse(app.buttons["Open player"].exists)
        capture("album")
        let song = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Tide'")).firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 3))
        song.press(forDuration: 0.8)
        let info = app.buttons["Track Info"]
        XCTAssertTrue(info.waitForExistence(timeout: 4))
        info.tap()
        XCTAssertTrue(app.staticTexts["Folder"].waitForExistence(timeout: 5))
        capture("track-info")
        app.buttons["Done"].firstMatch.tap()
        play.tap()
        let expand = app.buttons["Open player"]
        XCTAssertTrue(expand.waitForExistence(timeout: 6))
        expand.tap()
        let collapse = app.buttons["Close player"]
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        for label in ["Previous", "Next", "Shuffle"] {
            let frame = app.buttons[label].firstMatch.frame
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertGreaterThanOrEqual(frame.width, 44)
        }
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '48 kHz'")).firstMatch.exists)
        capture("player")
        collapse.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertTrue(expand.exists)
        let send = app.buttons["Send Album to Demo Pi…"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        let replace = app.buttons["Play on Pi…"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        replace.tap()
        app.buttons["Replace Queue and Play"].tap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 5))
        capture("demo-pi")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
    }
#endif

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
