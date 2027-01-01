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
    func testSonoraSliderSeeksInBothDirectionsAndStaysPaused() {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        for title in ["Try Offline Demo", "Soundcheck", "Play Album", "Pause", "Open player"] {
            let button = app.buttons[title].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 8), title)
            button.tap()
        }
        let player = app.scrollViews.containing(.button, identifier: "Close player").firstMatch
        let slider = player.sliders["Playback position"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        let play = player.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        for (target, seconds) in [(0.70, 10...15), (0.25, 2...6)] {
            slider.adjust(toNormalizedSliderPosition: target)
            let value = slider.value as? String ?? ""
            let position = Int(value.split(separator: ":").last ?? "") ?? -1
            XCTAssertTrue(seconds.contains(position), "Requested \(target), read \(value)")
            XCTAssertTrue(play.isHittable)
        }
        capture("local-seek")
        play.tap()
        XCTAssertTrue(player.buttons["Pause"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSonoraNowPlayingRotationAndTrackActions() {
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { device.orientation = .portrait }
        app.launch()
        for title in ["Try Offline Demo", "Soundcheck", "Play Album", "Open player"] {
            let button = app.buttons[title].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 8), title)
            button.tap()
        }
        let close = app.buttons["Close player"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        // The mini player stays mounted behind the sheet and has the same transport labels.
        let player = app.scrollViews.containing(.button, identifier: "Close player").firstMatch
        let pause = player.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        let play = player.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        let slider = app.sliders["Playback position"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        let elapsed = slider.value as? String
        let actions = app.buttons["Track actions"].firstMatch
        let route = app.buttons["AirPlay"].firstMatch
        XCTAssertTrue(route.isHittable)
        let routeSize = route.frame.size
        capture("local-portrait")
        device.orientation = .landscapeLeft
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        capture("local-landscape")
        let hidden = ["Close player", "Previous", "Play", "Next", "Shuffle"].filter {
            !player.buttons[$0].firstMatch.isHittable
        }
        guard actions.exists && hidden.isEmpty && slider.isHittable &&
                min(routeSize.width, routeSize.height) >= 44 else {
            return XCTFail("Unreachable without scrolling: \(hidden), seek visible: \(slider.isHittable), track actions: \(actions.exists), AirPlay: \(routeSize)")
        }
        XCTAssertTrue(actions.isHittable)
        XCTAssertGreaterThanOrEqual(actions.frame.height, 44)
        XCTAssertGreaterThanOrEqual(actions.frame.width, 44)
        XCTAssertGreaterThan(slider.frame.minX, app.frame.width * 0.30)
        XCTAssertEqual(elapsed, slider.value as? String)
        device.orientation = .portrait
        XCTAssertTrue(actions.isHittable)
        actions.tap()
        let info = app.buttons["Track Info"].firstMatch
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        capture("local-menu")
        info.tap()
        XCTAssertTrue(app.staticTexts["Folder"].waitForExistence(timeout: 5))
        app.buttons["Done"].firstMatch.tap()
        actions.tap()
        let pi = app.buttons["Play on Demo Pi…"].firstMatch
        XCTAssertTrue(pi.waitForExistence(timeout: 5))
        pi.tap()
        let propose = app.buttons["Play on Pi…"].firstMatch
        XCTAssertTrue(propose.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Add to Pi Queue"].exists)
        XCTAssertFalse(app.buttons["Stop"].exists)
        capture("local-proposal")
        propose.tap()
        XCTAssertTrue(app.buttons["Replace Queue and Play"].waitForExistence(timeout: 4))
        // Compact confirmation popovers can use the outside region as their cancel action.
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            app.otherElements["PopoverDismissRegion"].firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["Replace Queue and Play"].waitForNonExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Stop"].exists)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(elapsed, slider.value as? String)
        close.tap()
        XCTAssertTrue(app.buttons["Open player"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSonoraPlayingNextHandlesDuplicateTracks() {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        func tap(_ title: String) {
            let button = app.buttons[title].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 6), title)
            button.tap()
        }
        for title in ["Try Offline Demo", "Soundcheck", "Play Album", "Pause"] { tap(title) }
        let song = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Tide'")).firstMatch
        for action in ["Play Next", "Play Last"] {
            XCTAssertTrue(song.waitForExistence(timeout: 5))
            song.press(forDuration: 0.8)
            tap(action)
        }
        tap("Open player")
        tap("Track actions")
        tap("Playing Next")
        XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout: 5))
        let second = app.buttons["2. Tide, Sonora"].firstMatch
        let last = app.buttons["3. Tide, Sonora"].firstMatch
        XCTAssertTrue(second.isHittable && last.isHittable)
        XCTAssertGreaterThanOrEqual(second.frame.height, 44)
        capture("local-queue")
        tap("Done")
        let player = app.scrollViews.containing(.button, identifier: "Close player").firstMatch
        XCTAssertTrue(player.buttons["Play"].firstMatch.waitForExistence(timeout: 5))
        tap("Track actions")
        tap("Playing Next")
        // Edit on pause so even a short song cannot advance underneath the gesture.
        last.swipeLeft()
        // A partial swipe exposes Delete. A full swipe already removed the row.
        let delete = app.buttons["Delete"].firstMatch
        if delete.waitForExistence(timeout: 2) { delete.tap() }
        XCTAssertTrue(app.staticTexts["1 of 2"].waitForExistence(timeout: 5))
        XCTAssertFalse(last.exists)
        tap("2. Tide, Sonora")
        XCTAssertTrue(app.staticTexts["2 of 2"].waitForExistence(timeout: 5))
        XCTAssertFalse(second.exists)
        XCTAssertTrue(app.staticTexts["The queue ends after the current track."].exists)
        capture("local-queue-end")
        tap("Done")
        XCTAssertTrue(player.buttons["Pause"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSonoraLargeTextPlaybackControls() {
        let app = XCUIApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        for title in ["Try Offline Demo", "Soundcheck", "Play Album", "Open player"] {
            let button = app.buttons[title].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 8), title)
            if !button.isHittable { app.swipeUp() }
            button.tap()
        }
        let player = app.scrollViews.containing(.button, identifier: "Close player").firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        capture("local-large-title")
        let title = player.staticTexts["Tide"].firstMatch
        XCTAssertGreaterThan(title.frame.height, 44, "The title must honor the accessibility text size")
        let actions = player.buttons["Track actions"].firstMatch
        if !actions.isHittable { player.swipeUp() }
        XCTAssertTrue(actions.isHittable)
        let previous = player.buttons["Previous"].firstMatch
        let bounds = app.frame.intersection(player.frame)
        if !previous.isHittable || previous.frame.maxY > bounds.maxY - 12 { player.swipeUp() }
        capture("local-large-controls")
        let slider = player.sliders["Playback position"].firstMatch
        for label in ["Previous", "Next", "Shuffle", "Repeat"] {
            let control = player.buttons[label].firstMatch
            XCTAssertTrue(control.isHittable, label)
            XCTAssertTrue(bounds.contains(control.frame), label)
            XCTAssertGreaterThanOrEqual(control.frame.minX, slider.frame.minX - 1, label)
            XCTAssertLessThanOrEqual(control.frame.maxX, slider.frame.maxX + 1, label)
        }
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
