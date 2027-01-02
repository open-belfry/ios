import XCTest

// Screens that only a touch can open (native menus), for the screenshot job: the composer's ＋
// menu and a held message's menu, in demo mode. Each writes a PNG into $SHOTS_DIR (the CI
// passes TEST_RUNNER_SHOTS_DIR) named with $SHOTS_SUFFIX (light / dark).

final class MenuShots: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private func launch(_ screen: String, _ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-screen", screen] + more
        app.launch()
        sleep(5)
        return app
    }

    /// UI-137: the cards of the plus: a tap on the title spreads the other types with their names; one is taken.
    private func turn(_ app: XCUIApplication, _ id: String) {
        let title = app.descendants(matching: .any)["plus-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 6), "the plus has no title to tap")
        usleep(900_000) // (the card takes no tap while it comes up)
        title.tap()
        let card = app.descendants(matching: .any)[id].firstMatch
        // the card in front already: nothing to take
        guard card.waitForExistence(timeout: 3) else { title.tap(); return }
        usleep(400_000)
        card.tap()
        usleep(500_000)
    }

    /// The first element of LIST that can be tapped, waiting up to TIMEOUT seconds for one.
    private func hittable(_ list: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for i in 0..<min(list.count, 6) {
                let e = list.element(boundBy: i)
                if e.exists && e.isHittable { return e }
            }
            usleep(500_000)
        } while Date() < end
        return nil
    }

    /// Waits until E stops moving (the same frame twice, half a second apart; at most TIMEOUT): a
    /// conversation scrolls itself to its end after it opens, and a hold made while it still moves
    /// is taken as a scroll and opens no menu (main runs 46360967687 and 46355657063: no menu at all).
    private func waitStill(_ e: XCUIElement, timeout: TimeInterval = 10) {
        let end = Date().addingTimeInterval(timeout)
        var last = e.frame
        repeat {
            usleep(500_000)
            let now = e.frame
            if now == last && e.isHittable { return }
            last = now
        } while Date() < end
    }

    private func shot(_ name: String) {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SHOTS_DIR"], !dir.isEmpty else { return }
        let suffix = env["SHOTS_SUFFIX"].map { $0.isEmpty ? "" : "-" + $0 } ?? ""
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)\(suffix).png")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// UI-68: the QR code button on my profile opens the sheet (Profile link | E-mail). The
    /// screenshot hook never showed it (main 20b2e72); this taps the real button.
    func testProfileQR() {
        let app = launch("myprofile")
        guard let qr = hittable(app.buttons.matching(identifier: "profile-qr"), timeout: 15) else {
            shot("109h-profile-qr-no-button"); XCTFail("no QR code button on my profile"); return
        }
        waitStill(qr)
        qr.tap()
        let picker = app.segmentedControls["profile-qr-switch"]
        let opened = picker.waitForExistence(timeout: 8) || app.otherElements["profile-qr-switch"].waitForExistence(timeout: 2)
        sleep(1)
        shot("109h-profile-qr-sheet")
        XCTAssertTrue(opened, "the QR code button opened no sheet")
        guard opened else { return }
        let email = app.buttons["E-mail"]
        if email.waitForExistence(timeout: 3) { email.tap(); sleep(1) }
        shot("109i-profile-qr-sheet-email")
        XCTAssertTrue(app.buttons["profile-qr-copy"].exists, "no Copy in the QR sheet")
    }

    /// MSG-117: the field ends with a paper clip, the microphone and Send, no ＋; "Add…" in the
    /// menu under the bar opens a form, without a proposal (CH-140).
    func testAttachAndAdd() {
        var app = launch("composer")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("composer-attach").waitForExistence(timeout: 20), "no paper clip")
        XCTAssertFalse(any("composer-add").exists, "the field still has a ＋")
        // UI-138: one button, the microphone while nothing is written, Send at the same place once there is
        let mic = app.buttons["composer-mic"].firstMatch, send = app.buttons["composer-send"].firstMatch
        XCTAssertLessThan(any("composer-attach").frame.midX, mic.frame.midX, "the clip is not before the microphone")
        XCTAssertFalse(send.exists, "Send stands beside the microphone")
        let spot = mic.frame, room = any("composer-field").frame
        XCTAssertLessThanOrEqual(any("composer-field").frame.maxX, any("composer-attach").frame.minX + 6, "the text runs under the clip")
        shot("50-field")
        any("composer-field").tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 5), "the microphone went with the keyboard")
        any("composer-field").typeText("Hi")
        XCTAssertTrue(send.waitForExistence(timeout: 5), "words, and no Send")
        XCTAssertFalse(mic.exists, "the microphone stands beside Send")
        XCTAssertEqual(send.frame.midX, spot.midX, accuracy: 1, "Send is not where the microphone was")
        XCTAssertEqual(send.frame.width, spot.width, accuracy: 1, "Send is of another size")
        XCTAssertEqual(any("composer-field").frame.width, room.width, accuracy: 1, "the field changed its width")
        sleep(1)
        shot("50-field-send")
        any("composer-field").typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        XCTAssertTrue(mic.waitForExistence(timeout: 5), "nothing written, and no microphone")
        any("composer-attach").tap()
        XCTAssertTrue(app.buttons["Photos"].firstMatch.waitForExistence(timeout: 5), "the clip has no Photos")
        XCTAssertTrue(app.buttons["File"].firstMatch.exists, "the clip has no File")
        sleep(1)
        shot("50b-attach-menu")
        app.terminate()

        app = launch("details")
        XCTAssertTrue(any("pd-add").waitForExistence(timeout: 20), "the menu has no Add…")
        any("pd-add").tap()
        XCTAssertTrue(app.buttons["Meeting"].firstMatch.waitForExistence(timeout: 5), "Add… has no Meeting")
        XCTAssertTrue(app.buttons["Announcement"].firstMatch.exists, "a steward has no Announcement")
        XCTAssertFalse(app.buttons["Proposal"].firstMatch.exists, "a proposal is still offered")
        sleep(1)
        shot("50c-add")
        app.buttons["Meeting"].firstMatch.tap()
        sleep(2)
        shot("50d-add-meeting")
        XCTAssertFalse(any("pd-search").isHittable, "the menu stayed open")
        XCTAssertTrue(any("plus-field").waitForExistence(timeout: 6), "the plus did not open for a meeting")
        app.terminate()

        app = launch("dmtodos")
        XCTAssertTrue(any("dm-attach").waitForExistence(timeout: 25), "a conversation has no paper clip")
        XCTAssertTrue(any("composer-mic").exists, "a conversation has no microphone")
        shot("50e-conversation-field")
        any("dm-header").tap()
        XCTAssertTrue(any("cm-add").waitForExistence(timeout: 6), "a conversation's menu has no Add…")
        any("cm-add").tap()
        let todo = app.buttons["cm-add-todo"].firstMatch
        XCTAssertTrue(todo.waitForExistence(timeout: 5), "Add… has no To-do")
        todo.tap()
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 6), "the to-do's form did not open")
        shot("50f-conversation-add-todo")
    }

    func testMessageMenu() {
        let app = launch("feed")
        // a message row of the feed (the drawer, kept in the tree, holds the same words in a preview)
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-row' AND label CONTAINS %@", "read it tonight"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20))
        // a slow simulator may still be scrolling the feed to its end (or drawing the drawer's
        // copy first): wait for a copy that is on screen instead of asserting at once
        let msg = hittable(rows, timeout: 30)
        XCTAssertNotNil(msg, "the message row is not on screen")
        guard let msg else { return }
        // hold the message's text, not the row's centre: the face and the name above it open the
        // profile on a tap (run 44411728520: the hold ended on the profile, no menu)
        waitStill(msg)
        msg.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.8)).press(forDuration: 1.5)
        XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 6), "the message's menu did not open")
        sleep(1)
        shot("51-message-menu")
    }

    /// MSG-92: a long message is shortened the first time it is seen; Show more opens it.
    func testLongMessageIsShortenedAtOnce() {
        let app = launch("longfeedseen")
        guard let more = hittable(app.buttons.matching(identifier: "show-more"), timeout: 20) else { XCTFail("a long message has no Show more"); return }
        shot("51f-long-message")
        more.tap()
        XCTAssertTrue(app.buttons["show-less"].firstMatch.waitForExistence(timeout: 6), "Show more did not open it")
        shot("51g-long-message-open")
    }

    /// ENC-112: the card names the device and offers Share and Remove; one nobody names, Remove only.
    func testDeviceCards() {
        var app = launch("e3card")
        XCTAssertTrue(app.buttons["enc3-share"].firstMatch.waitForExistence(timeout: 20), "the card has no Share")
        XCTAssertTrue(app.staticTexts["Chrome on Android was added"].firstMatch.exists, "the card doesn't name the device")
        XCTAssertTrue(app.buttons["enc3-remove"].firstMatch.exists)
        shot("51d-device-card")
        app.terminate()
        // ENC-120: a share that fails says so on the card, with Try again; once shared nothing asks for an OK
        app = launch("e3card", ["-sharefails"])
        let share = app.buttons["enc3-share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 20))
        share.tap()
        XCTAssertTrue(app.staticTexts["It could not be shared."].firstMatch.waitForExistence(timeout: 6), "a failed share says nothing")
        XCTAssertEqual(share.label, "Try again")
        shot("51d-share-failed")
        share.tap()
        let shared = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: share)
        wait(for: [shared], timeout: 8)
        XCTAssertFalse(app.buttons["OK"].exists, "something asks for an OK after the share")
        sleep(1)
        shot("51d-shared")
        app.terminate()
        app = launch("e3cardunnamed")
        XCTAssertTrue(app.staticTexts["A device this app can't name was added"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["enc3-share"].firstMatch.exists, "a device nobody names is offered earlier messages")
        shot("51e-device-card-unnamed")
        let remove = app.buttons["enc3-remove"].firstMatch
        XCTAssertTrue(remove.exists)
        remove.tap()
        XCTAssertTrue(app.alerts["Remove this device?"].waitForExistence(timeout: 6))
    }

    func testKeyboardComposer() {
        let app = launch("composer")
        let field = app.descendants(matching: .any).matching(identifier: "composer-field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        answers(app, after: "focusing the composer")
        // a first tap can land while the screen settles: tap again until the keyboard is up
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        field.typeText("Hello from the demo")
        sleep(2)
        shot("53-composer-typing")
    }

    /// UI-100 + PRIV-54: the tall field at rest and with the keyboard (＋ and send inside), typing
    /// several lines keeps the keyboard, and in a published channel "Public on …" sits above the
    /// focused field; its ⓘ opens the sheet and OK brings the keyboard back.
    func testComposerTallAndPublicLine() {
        // (the repair café is the demo's published channel)
        let app = launch("publicchannel")
        let field = app.descendants(matching: .any).matching(identifier: "composer-field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        XCTAssertFalse(app.descendants(matching: .any)["public-line"].firstMatch.exists, "the Public line shows without the focus")
        shot("66a-composer-rest")
        field.tap()
        answers(app, after: "focusing the tall composer")
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        XCTAssertTrue(app.descendants(matching: .any)["public-line"].firstMatch.waitForExistence(timeout: 5), "no Public line above the focused field of a published channel")
        shot("66b-composer-focus-public")
        field.typeText("Can I borrow it from 10? I'll bring it back by noon and leave it by the shed door, the code still works for me from last time")
        answers(app, after: "typing three lines")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "typing closed the keyboard")
        sleep(1)
        shot("66c-composer-lines")
        let info = app.buttons["public-line-info"].firstMatch
        XCTAssertTrue(info.exists, "the Public line has no ⓘ")
        info.tap()
        let ok = app.buttons["public-info-ok"].firstMatch
        XCTAssertTrue(ok.waitForExistence(timeout: 5), "ⓘ opened no sheet")
        sleep(1)
        shot("66d-public-sheet")
        ok.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6), "the keyboard did not come back after OK")
        XCTAssertTrue(app.descendants(matching: .any)["public-line"].firstMatch.waitForExistence(timeout: 3))
    }

    /// MSG-113: a request nobody decided says "Waiting for a decision ⓘ" in the feed and opened;
    /// its ⓘ names who can decide; opened, a steward gets Approve / Decline under the message.
    func testWaitingForADecision() {
        let app = launch("reqclose")
        let waiting = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Waiting for a decision'")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 20), "no waiting line in the feed")
        XCTAssertFalse(app.buttons["Approve"].exists, "buttons in the feed")
        shot("67a-waiting-feed")
        waiting.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'can approve or decline this'")).firstMatch.waitForExistence(timeout: 5), "ⓘ opened no sheet")
        sleep(1)
        shot("67b-waiting-sheet")
        app.buttons["Done"].firstMatch.tap()
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The long ladder'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Approve"].firstMatch.waitForExistence(timeout: 8), "opened, a steward sees no Approve")
        XCTAssertTrue(app.buttons["Decline"].firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Waiting for a decision'")).firstMatch.exists, "no waiting line in the opened message")
        sleep(1)
        shot("67c-waiting-opened")
    }

    /// PRIV-54 in a thread of a published channel: the line above the focused reply field.
    func testPublicLineInAThread() {
        let app = launch("publicchannel")
        let field = app.descendants(matching: .any).matching(identifier: "composer-field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        // a tap on a message opens it (MSG-113)
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'sewing machine'")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        message.tap()
        let reply = app.textViews.matching(NSPredicate(format: "label BEGINSWITH 'Reply'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 8), "the message did not open")
        reply.tap()
        answers(app, after: "focusing a public thread's reply field")
        XCTAssertTrue(app.descendants(matching: .any)["public-line"].firstMatch.waitForExistence(timeout: 6), "no Public line in a thread of a published channel")
        sleep(1)
        shot("68-public-thread")
        // Reply in the message's menu: the same line above its field
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 8), "back did not return to the channel")
        sleep(1)
        message.press(forDuration: 1.5)
        XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 6), "the message's menu did not open")
        app.buttons["Reply"].tap()
        answers(app, after: "Reply in a public channel")
        // (Reply opens the message with its field; focus it if it is not yet)
        let replyField = app.textViews.matching(NSPredicate(format: "label BEGINSWITH 'Reply'")).firstMatch
        if replyField.waitForExistence(timeout: 6), !app.descendants(matching: .any)["public-line"].firstMatch.exists { replyField.tap() }
        XCTAssertTrue(app.descendants(matching: .any)["public-line"].firstMatch.waitForExistence(timeout: 8), "no Public line after Reply in a published channel")
        XCTAssertTrue(app.buttons["public-line-info"].firstMatch.exists, "the Public line after Reply has no ⓘ")
        sleep(1)
        shot("68b-public-reply")
    }

    /// The event is one page: scrolled, its title goes into the bar and the four parts stay under it;
    /// pulled down at a part's top, and with a tap on the bar's title, the whole of it is back.
    func testEventPage() {
        var app = launch("event")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("event-title").waitForExistence(timeout: 15), "the event did not open")
        XCTAssertFalse(any("event-handle").exists, "the event still has a handle")
        sleep(1)
        shot("80-event-top")
        func down() { for _ in 0..<5 where !(any("event-tiny").exists && any("event-tiny").isHittable && any("event-parts").frame.minY < 170) { app.swipeUp() } }
        down()
        XCTAssertTrue(any("event-tiny").isHittable, "the bar does not say the event")
        XCTAssertLessThan(any("event-parts").frame.minY, 170, "the parts do not stand under the bar")
        shot("81-event-compact")
        app.segmentedControls["event-parts"].firstMatch.buttons["Attendees"].tap()
        XCTAssertTrue(app.staticTexts["Hosts"].firstMatch.waitForExistence(timeout: 6))
        sleep(1)
        shot("81b-event-compact-attendees")
        for _ in 0..<3 where !any("event-title").isHittable { app.swipeDown() }
        XCTAssertTrue(any("event-title").isHittable, "pulled down, the event's own words do not come back")
        down()
        any("event-tiny").tap()
        sleep(1)
        XCTAssertTrue(any("event-title").isHittable, "a tap on the bar's title does not go back to the top")
        any("event-details").tap()
        XCTAssertTrue(app.navigationBars["Details"].firstMatch.waitForExistence(timeout: 6), "no Details")
        sleep(1)
        shot("81c-event-details")
        // with large text, for the eye: the top, and the parts under the bar
        for (name, size) in [("xxxl", "UICTContentSizeCategoryXXXL"), ("ax2", "UICTContentSizeCategoryAccessibilityL")] {
            app.terminate()
            app = launch("event", ["-UIPreferredContentSizeCategoryName", size])
            XCTAssertTrue(any("event-title").waitForExistence(timeout: 15), "the event did not open with \(name) text")
            shot("81d-event-\(name)")
            down()
            XCTAssertTrue(any("event-tiny").isHittable, "the bar does not say the event with \(name) text")
            shot("81e-event-compact-\(name)")
        }
    }

    /// The event's chat with the keyboard up (the header steps out of the way).
    /// The app answers within seconds after WHAT: a hang (the main thread never idle) takes the
    /// whole query timeout, a slow simulator a few seconds.
    private func answers(_ app: XCUIApplication, after what: String, file: StaticString = #filePath, line: UInt = #line) {
        let t0 = Date()
        _ = app.navigationBars.count
        let took = Date().timeIntervalSince(t0)
        XCTAssertLessThan(took, 20, "the app did not answer for \(Int(took)) s after \(what): it hangs", file: file, line: line)
    }

    /// The event's chat with the keyboard up (the header steps out of the way), three times: focus,
    /// type, dismiss. The app must answer within seconds after each step (a freeze was seen here).
    /// Every part is written with the round plus: the card, its keyboard, what was written in the chat.
    func testEventChatTyping() {
        let app = launch("event")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func said(_ t: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", t)).firstMatch }
        for round in 1...2 {
            XCTAssertTrue(any("event-plus").waitForExistence(timeout: 15), "the event has no plus")
            sleep(1)
            any("event-plus").tap()
            answers(app, after: "opening the plus (round \(round))")
            XCTAssertTrue(any("plus-title").waitForExistence(timeout: 6), "the plus opened nothing")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "no keyboard (round \(round))")
            app.typeText("On my way \(round)")
            answers(app, after: "typing (round \(round))")
            sleep(1)
            shot("82-event-plus-\(round)")
            guard let send = app.buttons.matching(NSPredicate(format: "label == %@", "Send")).allElementsBoundByIndex.last(where: { $0.isHittable }) else { return XCTFail("no Send") }
            send.tap()
            XCTAssertTrue(said("On my way \(round)").waitForExistence(timeout: 10), "what was sent is not in the chat")
            answers(app, after: "sending (round \(round))")
        }
        sleep(1)
        shot("82-event-plus-sent")
    }

    /// UI-99 (Xavier, 21 Dec): a screen opened from a channel's pull-down, then back: the same
    /// channel with its menu still open.
    func testPullDownStaysOpen() {
        let app = launch("website") // #website holds pictures and a PDF
        let header = app.descendants(matching: .any)["channel-header"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the channel has no header")
        header.tap()
        let files = app.descendants(matching: .any)["pd-files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 6), "the menu has no Files row")
        files.tap()
        XCTAssertTrue(app.descendants(matching: .any)["files-chip-images"].firstMatch.waitForExistence(timeout: 6), "Files did not open")
        shot("62-files-from-menu")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(2)
        let again = app.descendants(matching: .any)["pd-files"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 5), "back from Files: the menu is closed")
        shot("62b-menu-still-open")
        // and it still works: the same row opens Files again
        again.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["files-chip-images"].firstMatch.waitForExistence(timeout: 6), "back from Files: the menu's rows do not answer")
        // channels/files-large: a picture opens large with "3 of 24", not the page dots
        let picture = app.descendants(matching: .any)["files-grid"].firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 5), "Files has no grid of pictures")
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let counter = app.staticTexts["lightbox-counter"].firstMatch
        XCTAssertTrue(counter.waitForExistence(timeout: 6), "a picture opened from Files has no counter")
        shot("62c-files-large")
        // which picture the tap lands on depends on the grid; the words are what is checked
        XCTAssertNotNil(counter.label.range(of: "^[0-9]+ of [0-9]+$", options: .regularExpression), "the counter reads \(counter.label)")
        // UI-103: ✕, Save, who posted it, and "Go to the message ›" which closes the viewer and opens the post
        XCTAssertTrue(app.buttons["lightbox-close"].firstMatch.exists, "the viewer has no ✕")
        XCTAssertTrue(app.buttons["lightbox-save"].firstMatch.exists, "the viewer has no Save")
        XCTAssertTrue(app.descendants(matching: .any)["lightbox-who"].firstMatch.exists, "the viewer does not say who posted the picture")
        let goTo = app.buttons["lightbox-go"].firstMatch
        XCTAssertTrue(goTo.exists, "the viewer has no Go to the message")
        goTo.tap()
        XCTAssertFalse(counter.waitForExistence(timeout: 3), "Go to the message did not close the viewer")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "message-row").firstMatch.waitForExistence(timeout: 10), "Go to the message did not open the channel")
        XCTAssertTrue(header.isHittable, "Go to the message left something over the channel")
        sleep(1)
        shot("62d-went-to-the-message")
    }

    /// CH-123 (boards groups/settings-tags, -tags-typing): a group's tags are chips with ✕; "Add a
    /// tag" adds one on Return.
    func testGroupTags() {
        let app = launch("grouptags")
        let add = app.textFields["group-tag-add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15), "the group's Settings have no Add a tag")
        XCTAssertTrue(app.descendants(matching: .any)["group-tag-remove-garden"].firstMatch.waitForExistence(timeout: 5), "the group's tag is not a chip with ✕")
        shot("137b-group-tags")
        add.tap()
        add.typeText("Seed Swap")
        shot("137c-group-tags-typing")
        add.typeText("\n")
        XCTAssertTrue(app.descendants(matching: .any)["group-tag-remove-seed-swap"].firstMatch.waitForExistence(timeout: 5), "Return did not add the tag (lower case, - for the space)")
        app.descendants(matching: .any)["group-tag-remove-garden"].firstMatch.tap()
        usleep(800_000)
        XCTAssertFalse(app.descendants(matching: .any)["group-tag-remove-garden"].firstMatch.exists, "✕ did not remove the tag")
    }

    /// Event applications, step 1: a host reads an application's answers; the option's label shows,
    /// a question without an answer says so, and the count of unanswered required questions.
    func testApplicationAnswers() {
        let app = launch("application")
        XCTAssertTrue(app.descendants(matching: .any)["application-screen"].firstMatch.waitForExistence(timeout: 15), "the application did not open")
        XCTAssertTrue(app.staticTexts["Lena Fischer"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["application-state"].firstMatch.label.contains("Asking"))
        XCTAssertTrue(app.descendants(matching: .any)["application-answer-bring"].firstMatch.label.contains("Seeds and two spades"))
        XCTAssertTrue(app.descendants(matching: .any)["application-answer-food"].firstMatch.label.contains("Vegetarian"))
        XCTAssertTrue(app.descendants(matching: .any)["application-answer-days"].firstMatch.label.contains("No answer yet"))
        shot("71a-application-answers")
        let missing = app.descendants(matching: .any)["application-missing"].firstMatch
        for _ in 0..<3 where !missing.exists { app.swipeUp(); usleep(500_000) }
        XCTAssertTrue(missing.exists, "no line about the unanswered question")
        XCTAssertTrue(missing.label.contains("Hasn't answered 1 question"))
    }

    /// Applying where the belfry keeps applications as threads: the event's web page opens in
    /// Safari's view INSIDE the app (the address is also our universal link: it must not hand the
    /// page to the app, and the app stays in front).
    func testApplyOpensTheWebPageInsideTheApp() {
        let app = launch("applyweb")
        // Safari's view shows the site's name in its bar and a close button ("Done" before iOS 26, ✕ since)
        let site = safariBar(app)
        XCTAssertTrue(site.waitForExistence(timeout: 40), "the web page did not open in Safari's view")
        XCTAssertEqual(app.state, .runningForeground, "the app left the front: the page went to another app")
        shot("72-apply-web-page")
        // its close button is the first of its bar, top left ("Done" before iOS 26, ✕ since): tapped by
        // its place (Safari's view is another process; a query for its buttons found another "Close"
        // and what it says of the bar is not reliable after the first read, run 51353246816)
        let back = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR label == %@", "composer-attach", "Town square")).firstMatch
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.093, dy: 0.098)).tap()
        if !back.waitForExistence(timeout: 6) {
            let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Close"])).firstMatch
            if done.exists { done.tap() }
        }
        _ = back.waitForExistence(timeout: 6)
        shot("72b-apply-web-page-closed")
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(back.exists, "closing the page did not come back to the app's screen")
    }

    /// The event page's Asking and Earlier rows open an application.
    /// The address in the bar of Safari's own view: the site's name alone (a message that quotes
    /// a link of the site is not it), or the bar's own element.
    private func safariBar(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@ OR value ==[c] %@ OR identifier == %@", "demo.belfry.sh", "demo.belfry.sh", "URL")).firstMatch
    }

    /// What an uploaded build shows (`HostApplications` off): an event I host keeps its Asking
    /// section with Approve and Decline, no row opens an application; an application's group and
    /// a hosts' group are read only, without "View application".
    func testHostScreensOff() {
        let app = launch("applications", ["-hostapps-off"])
        let approve = app.buttons["Approve"].firstMatch
        for _ in 0..<8 where !(approve.exists && approve.isHittable) { app.swipeUp(); usleep(600_000) }
        shot("76-host-screens-off")
        XCTAssertTrue(approve.exists, "no Approve on the waiting request")
        XCTAssertTrue(app.buttons["Decline"].firstMatch.exists, "no Decline on the waiting request")
        XCTAssertTrue(app.staticTexts["Emma Lind"].firstMatch.exists, "the waiting request is not there")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ OR identifier BEGINSWITH %@", "application-row-", "request-line"))
        XCTAssertEqual(rows.count, 0, "the switched-off rows show")
        XCTAssertFalse(app.staticTexts["Lena Fischer"].firstMatch.exists, "an application shows on the event")
        app.terminate()
        for screen in ["appthread", "apphosts"] {
            let g = launch(screen, ["-hostapps-off"])
            XCTAssertTrue(g.descendants(matching: .any)["appgroup-context"].firstMatch.waitForExistence(timeout: 15), "\(screen): the group did not open")
            XCTAssertFalse(g.descendants(matching: .any)["appgroup-application"].firstMatch.exists || g.staticTexts["View application"].firstMatch.exists, "\(screen): View application shows")
            XCTAssertTrue(g.buttons["appgroup-open-web"].firstMatch.exists, "\(screen): no Open button")
            XCTAssertFalse(g.descendants(matching: .any)["composer-field"].firstMatch.exists, "\(screen): a composer")
            shot("76b-\(screen)-off")
            g.terminate()
        }
    }

    /// EV-118: a ticket of the parent event at the door. The question says which ticket it is; the
    /// yes signs them up and checks them in; a pass with nothing left offers no yes.
    func testATicketOfTheParentEvent() {
        func text(_ app: XCUIApplication, _ words: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        }
        let app = launch("eventsignup")
        let yes = app.buttons["signup-yes"].firstMatch
        XCTAssertTrue(yes.waitForExistence(timeout: 25), "no question about the ticket")
        XCTAssertTrue(text(app, "2-week pass").exists && text(app, "Mill festival").exists, "which ticket it is isn't said")
        XCTAssertTrue(text(app, "Not signed up for Repair café").exists)
        XCTAssertTrue(text(app, "No places left. You can still let them in.").exists)
        XCTAssertTrue(text(app, "Test ticket").exists)
        shot("79a-checkin-parent")
        yes.tap()
        XCTAssertTrue(text(app, "Noor Haddad · checked in").waitForExistence(timeout: 8), "the yes did not check them in")
        shot("79b-checkin-done")
        app.terminate()
        let pass = launch("eventsignuppass")
        XCTAssertTrue(pass.buttons["signup-yes"].firstMatch.waitForExistence(timeout: 25))
        XCTAssertTrue(text(pass, "2 of 3 days used").exists)
        XCTAssertTrue(text(pass, "This uses the last day").exists)
        shot("79c-checkin-pass-count")
        pass.terminate()
        let used = launch("eventsignupused")
        XCTAssertTrue(text(used, "All 3 days are used").waitForExistence(timeout: 25))
        XCTAssertFalse(used.buttons["signup-yes"].firstMatch.exists, "a used up pass offers a yes")
        shot("79d-checkin-used-up")
    }

    /// EV-111: the system's "Add to Apple Wallet" under the ticket's QR code. The demo has no belfry
    /// behind it: a tap says so in one line, the QR code stays, and no address is ever shown.
    func testAddToWallet() {
        let app = launch("ticket")
        let qr = app.descendants(matching: .any)["ticket-qr"].firstMatch
        XCTAssertTrue(qr.waitForExistence(timeout: 20), "no ticket")
        let add = app.descendants(matching: .any)["ticket-wallet"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "no Wallet button under the QR code")
        XCTAssertGreaterThan(add.frame.minY, qr.frame.minY, "the button is not under the QR code")
        shot("78-ticket-wallet")
        add.tap()
        let said = app.staticTexts["ticket-wallet-error"].firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 30), "a tap that can't work says nothing")
        XCTAssertFalse(said.label.contains("http") || said.label.contains("pkpass"), "an address is shown: \(said.label)")
        XCTAssertTrue(qr.exists)
        shot("78b-ticket-wallet-offline")
    }

    /// EV-65: Save asks first, says what changed and offers to tell the people going: on, because
    /// the place changed. Then the event's chat has the line.
    func testTellThePeopleGoing() {
        let app = launch("eventsave")
        let bar = app.navigationBars["Save changes?"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 25), "Save did not ask")
        XCTAssertTrue(app.staticTexts["Place: The big hall"].firstMatch.exists, "what changed is not said")
        let times = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Ends at' OR label BEGINSWITH 'Until' OR label BEGINSWITH 'Starts at' OR label BEGINSWITH 'Now on'"))
        XCTAssertEqual(times.count, 0, "opening the form moved the event's times")
        let tell = app.switches["event-tell"].firstMatch
        XCTAssertTrue(tell.exists, "no switch to tell the people going")
        XCTAssertTrue(tell.label.contains("Tell the 1 person going"), tell.label)
        XCTAssertEqual(tell.value as? String, "1", "off, though the place changed")
        shot("77-save-changes")
        app.buttons["event-save-changes"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "📅 Place: The big hall")).firstMatch.waitForExistence(timeout: 12), "no line in the event's chat")
        XCTAssertFalse(bar.exists)
        shot("77b-told-in-the-chat")
    }

    /// Apply on a real ticket of the demo, on a belfry with application threads: the event's web
    /// page comes up in Safari's view, inside the app, and no Apply sheet opens.
    func testApplyButtonOpensTheWebPage() {
        let app = launch("eventapplyticket")
        let apply = app.buttons["Apply"].firstMatch
        _ = apply.waitForExistence(timeout: 15)
        shot("74a-apply-button")
        XCTAssertTrue(apply.exists, "the demo's ticket by application has no Apply button")
        if !apply.exists { return }
        apply.tap()
        let site = safariBar(app)
        XCTAssertTrue(site.waitForExistence(timeout: 40), "Apply did not open the event's web page in Safari's view")
        XCTAssertEqual(app.state, .runningForeground, "the app left the front: the page went to another app")
        XCTAssertFalse(app.staticTexts["Apply for Fixer"].firstMatch.exists || app.navigationBars["Apply for Fixer"].firstMatch.exists, "the Apply sheet opened as well")
        shot("74b-apply-button-web-page")
    }

    /// Every kind of conversation opens as a whole screen and the app is still there a few seconds
    /// later: opening one sends a seen mark and receipts by itself, and in an application's thread
    /// or a hosts' group those are refused (Android 0.29.1 crashed
    /// there). Those three are read only: a line where the composer would be.
    func testEveryKindOfConversationOpens() {
        let plain = ["town", "pod", "grouparchived", "mailfeed", "conversation", "notesempty", "dmthread", "outsidethread"]
        for screen in plain + ["appthread", "apphosts", "appmine"] {
            let app = launch(screen)
            sleep(4)
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "\(screen): the app is gone")
            answers(app, after: "opening \(screen)")
            if !plain.contains(screen) {
                XCTAssertTrue(app.descendants(matching: .any)["appgroup-context"].firstMatch.waitForExistence(timeout: 10), "\(screen): the group did not open")
                XCTAssertTrue(app.staticTexts["Answer in the web chat for now"].firstMatch.exists, "\(screen): no line where the composer would be")
                XCTAssertTrue(app.buttons["appgroup-open-web"].firstMatch.exists, "\(screen): no Open button")
                XCTAssertFalse(app.descendants(matching: .any)["composer-field"].firstMatch.exists, "\(screen): a composer that would send nothing")
                XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "couldn’t", "error")).count, 0, "\(screen): an error for something the person did not do")
                shot("73-\(screen)")
                sleep(3)
                XCTAssertEqual(app.state, .runningForeground, "\(screen): the app is gone after its automatic writes")
            }
            app.terminate()
        }
    }

    func testApplicationRows() {
        let app = launch("applications")
        let row = app.descendants(matching: .any)["application-row-pod-apply-demo-7c2e"].firstMatch
        for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp(); usleep(600_000) }
        // the Earlier row too, clear of the screen's foot
        let last = app.descendants(matching: .any)["application-row-pod-apply-demo-9d41"].firstMatch
        for _ in 0..<4 where !(last.exists && last.frame.maxY < app.frame.height * 0.8) { app.swipeUp(); usleep(600_000) }
        shot("71b-application-rows")
        XCTAssertTrue(row.waitForExistence(timeout: 8), "the event has no Asking row")
        if !row.exists { return }
        XCTAssertTrue(row.label.contains("Lena Fischer") && row.label.contains("Answers sent"), row.label)
        XCTAssertTrue(app.descendants(matching: .any)["application-row-pod-apply-demo-9d41"].firstMatch.label.contains("Declined"))
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["application-screen"].firstMatch.waitForExistence(timeout: 8), "the row did not open the application")
        XCTAssertTrue(app.descendants(matching: .any)["application-answer-food"].firstMatch.label.contains("Vegetarian"))
    }

    /// CH-128: one "Reachable by e-mail" switch in a channel's Settings; off: no address, nothing
    /// else about e-mail.
    func testReachableByEmail() {
        let app = launch("chsettings")
        let sw = app.switches["settings-mail-on"].firstMatch
        for _ in 0..<6 where !(sw.exists && sw.isHittable) { app.swipeUp(); usleep(600_000) }
        XCTAssertTrue(sw.waitForExistence(timeout: 6), "Settings have no Reachable by e-mail switch")
        XCTAssertEqual(sw.value as? String, "1")
        XCTAssertTrue(app.descendants(matching: .any)["settings-address"].firstMatch.exists, "on: no address")
        shot("137d-settings-email-on")
        sw.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        sleep(1)
        XCTAssertEqual(sw.value as? String, "0", "the switch did not turn off")
        XCTAssertFalse(app.descendants(matching: .any)["settings-address"].firstMatch.exists, "off: the address still shows")
        XCTAssertFalse(app.switches["E-mails from anyone"].firstMatch.exists, "off: E-mails from anyone still shows")
        shot("137e-settings-email-off")
    }

    /// EV-98: a Video call switch, off by default; on: the belfry's proposal in a field right below
    /// that can be edited (EV-93); off again: no link.
    func testMeetingLink() {
        let app = launch("meetingform")
        let add = app.switches["meeting-video-switch"].firstMatch
        for _ in 0..<4 where !(add.exists && add.isHittable) { app.swipeUp(); usleep(600_000) }
        XCTAssertTrue(add.waitForExistence(timeout: 6), "the form has no Video call switch")
        XCTAssertEqual(add.value as? String, "0", "Video call is not off by default")
        XCTAssertFalse(app.textFields["meeting-video-field"].firstMatch.exists, "a link shows while Video call is off")
        shot("61a-meeting-call-off")
        add.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let field = app.textFields["meeting-video-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Video call on shows no link field")
        XCTAssertTrue(((field.value as? String) ?? "").hasPrefix("https://"), "the field does not hold the proposed link")
        shot("61b-meeting-link")
        field.tap()
        field.typeText("x")
        XCTAssertTrue(((field.value as? String) ?? "").contains("x"), "the link cannot be edited")
    }

    /// Today's header opens the accounts menu (Home canvas, home/today-belfry-tap): one row per
    /// account with "address · role", the open one checked, then Add an account and Accounts.
    func testTodayMenu() {
        let app = launch("home")
        let header = app.buttons["today-belfry"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), "Today has no belfry header")
        header.tap()
        XCTAssertTrue(app.buttons["Add a community"].firstMatch.waitForExistence(timeout: 5), "the menu has no Add a community")
        XCTAssertTrue(app.buttons["Accounts"].firstMatch.exists, "the card has no Accounts")
        sleep(1)
        shot("56-today-menu")
    }

    /// UI-126: another community is added as the very first one is: which one, then who you are there.
    func testAddACommunity() {
        let app = launch("home")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("today-account").waitForExistence(timeout: 15), "no picture at the right")
        any("today-belfry").tap()
        let add = app.buttons["Add a community"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "the menu has no Add a community")
        add.tap()
        XCTAssertTrue(app.staticTexts["Add a community"].firstMatch.waitForExistence(timeout: 8), "it does not ask which community")
        XCTAssertTrue(any("find-address").exists, "no field for its address")
        XCTAssertFalse(any("find-continue").isEnabled, "the address is not empty at first")
        XCTAssertFalse(app.buttons["Try the demo"].exists, "the demo is offered")
        sleep(1)
        shot("56c-add-a-community")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(any("today-belfry").waitForExistence(timeout: 6), "Cancel does not lead back")
    }

    /// The system menu, tidied (tiles, one short line, a Picker's checkmark): Xavier's third option.
    func testTodayMenu2() {
        let app = launch("todaymenu2")
        let header = app.buttons["today-belfry"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), "Today has no belfry header")
        header.tap()
        XCTAssertTrue(app.buttons["Add a community"].firstMatch.waitForExistence(timeout: 5), "the menu has no Add a community")
        sleep(1)
        shot("56e-today-menu2")
    }

    /// 50 messages arrive in the open channel: the app itself builds no snapshot on the main
    /// thread for them (the lead, 23 Dec), and the last one is on screen.
    func testABurstInTheApp() {
        let app = launch("burst")
        let said = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Built on main:")).firstMatch
        // looked for only once it should be over: each look runs on the app's own main thread, and on a
        // slow Mac looking all along kept the burst itself from ending (run 52092719193, 2 of 15)
        sleep(12)
        let ended = said.waitForExistence(timeout: 90)
        if !ended { shot("75f-burst-not-ended") }
        XCTAssertTrue(ended, "the burst did not end")
        XCTAssertEqual(said.label, "Built on main: 0")
        shot("75f-burst")
        print("feed: \(said.value as? String ?? "no trace")")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Burst 49")).firstMatch.exists, "the last message is not on screen")
    }

    /// The counts: news in one conversation on Messages and in one group on Groups, never Town, which
    /// has news too.
    func testTabBarCounts() {
        let app = launch("barcounts")
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 15), "no system tab bar")
        sleep(3)
        shot("75g-bar-counts")
        func said(_ t: String) -> String { let b = bar.buttons[t].firstMatch; return "\(b.label) \(b.value as? String ?? "")" }
        print("bar: [\(said("Messages"))] [\(said("Calendar"))] [\(said("Town"))]")
        XCTAssertTrue(said("Messages").contains("1"), "Messages does not count the conversation: \(said("Messages"))")
        XCTAssertTrue(said("Groups").contains("1"), "Groups does not count the group: \(said("Groups"))")
        XCTAssertNil(said("Town").rangeOfCharacter(from: .decimalDigits), "a count on Town: \(said("Town"))")
    }

    /// Someone reading older messages stays there when new ones arrive.
    func testABurstLeavesTheReaderAlone() {
        let app = launch("burstlater")
        app.swipeDown(); app.swipeDown()
        sleep(1)
        shot("75h-reading-older")
        let said = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Built on main:")).firstMatch
        // looked for only once it should be over: each look runs on the app's own main thread, and on a slow
        // Mac looking all along kept the burst from ending (testABurstInTheApp; run 53226027357)
        sleep(8)
        XCTAssertTrue(said.waitForExistence(timeout: 90), "the burst did not end")
        shot("75i-reading-older-after")
        let last = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Burst 49")).firstMatch
        XCTAssertFalse(last.exists && last.isHittable, "the feed moved under someone reading older messages")
    }

    /// A screen opened from a channel stays open: nothing in the tab bar rebuilds the place under it
    /// while the first messages come in.
    func testAnOpenedPlaceStays() {
        let app = launch("filesimages")
        let files = app.navigationBars["Files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 20), "Files did not open")
        for _ in 0..<8 { sleep(1); XCTAssertTrue(files.exists, "Files closed by itself") }
        shot("75j-files-stays")
        app.terminate()
        // and the channel under it opens on its newest message
        let web = launch("website")
        sleep(6)
        shot("75k-website-at-its-end")
        let last = web.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "the map works again")).firstMatch
        XCTAssertTrue(last.exists && last.isHittable, "the channel did not open on its newest message")
    }

    /// Town's chips scroll sideways: until the one asked for can be tapped.
    private func reachChip(_ app: XCUIApplication, _ id: String) {
        let chip = app.descendants(matching: .any)[id].firstMatch
        _ = chip.waitForExistence(timeout: 15)
        let y = chip.frame.midY / app.frame.height
        for _ in 0..<8 where !(chip.isHittable && chip.frame.maxX <= app.frame.width + 1) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: y)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: y)))
            usleep(600_000)
        }
    }

    /// Town: every channel as one conversation, its newest message and the field at the bottom; a
    /// chip is that channel, tapped again it is All; the field says where it writes.
    func testTownIsOneConversation() {
        let app = launch("townall")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func field(_ words: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == %@ OR label == %@", words, words)).firstMatch }
        XCTAssertTrue(any("town-title").waitForExistence(timeout: 20), "Town has no title")
        sleep(4)
        shot("57a-town-all")
        XCTAssertFalse(field("Message Town square").exists, "Town still has a field at its foot")
        XCTAssertTrue(any("round-plus").isHittable, "Town has no plus")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "message-row").firstMatch.exists, "no message in Town")
        reachChip(app, "town-chip-garden-3f2a")
        any("town-chip-garden-3f2a").tap()
        XCTAssertTrue(any("channel-header").waitForExistence(timeout: 8), "the chip did not show the channel")
        sleep(1)
        shot("57b-town-garden")
        XCTAssertTrue(any("town-chip-garden-3f2a").exists, "the chips are gone")
        reachChip(app, "town-chip-garden-3f2a")
        any("town-chip-garden-3f2a").tap()
        XCTAssertTrue(any("town-title").waitForExistence(timeout: 8), "the picked chip tapped again did not go back to All")
        // a message opens its thread, and back is All again
        // one in the middle of the screen: the topmost may lie under the bars
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-row' AND label CONTAINS %@", "read it tonight"))
        sleep(3) // back on All: the feed goes to its end while its rows are measured
        guard let row = hittable(rows, timeout: 10) else { return XCTFail("no message to open") }
        waitStill(row)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.75)).tap()
        sleep(2)
        shot("57c-town-thread")
        XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 6), "a tap on a message's words did not open its thread")
        XCTAssertFalse(any("town-title").exists && any("town-title").isHittable, "a tap on a message opened nothing")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(any("town-title").waitForExistence(timeout: 8), "back did not return to Town")
    }

    /// Town is written with the round plus: the keyboard is up at once, the card says where it goes, what is
    /// typed stays, and under a chip it goes to that channel.
    func testTownPlus() {
        let app = launch("townall")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func said(_ t: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-row' AND label CONTAINS %@", t)).firstMatch }
        func open(_ to: String) {
            XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15), "no plus")
            sleep(1)
            any("round-plus").tap()
            XCTAssertTrue(any("plus-to").waitForExistence(timeout: 6), "the plus opened nothing")
            XCTAssertTrue(any("plus-to").label.contains(to), "it does not say where it goes: \(any("plus-to").label)")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "the keyboard is not up")
        }
        func send() {
            guard let b = app.buttons.matching(NSPredicate(format: "label == %@", "Send")).allElementsBoundByIndex.last(where: { $0.isHittable }) else { return XCTFail("no Send") }
            b.tap()
        }
        open("Town square")
        XCTAssertTrue(any("composer-attach").exists && any("composer-mic").exists, "no paper clip or microphone in the plus")
        app.typeText("Tea at four")
        sleep(1)
        shot("59a-town-plus")
        // closed and opened again: the words are there
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        sleep(1)
        shot("59b-town-plus-waits")
        open("Town square")
        send()
        XCTAssertTrue(said("Tea at four").waitForExistence(timeout: 10), "what the plus sent is not in Town")
        answers(app, after: "sending from the plus")
        sleep(1)
        shot("59c-town-sent")
        reachChip(app, "town-chip-garden-3f2a")
        any("town-chip-garden-3f2a").tap()
        XCTAssertTrue(any("channel-header").waitForExistence(timeout: 8))
        open("#Garden")
        app.typeText("The beans are up")
        sleep(1)
        shot("59d-town-garden-plus")
        send()
        XCTAssertTrue(said("The beans are up").waitForExistence(timeout: 10), "what the plus sent is not in the picked channel")
        any("round-plus").tap()
        turn(app, "plus-kind-todo")
        XCTAssertTrue(any("plus-anybody").waitForExistence(timeout: 6), "a to-do in a channel is not offered to anybody")
        sleep(1)
        shot("59e-town-garden-todo")
    }

    /// A meeting made with the plus in a picked channel is that channel's, made at once or through More….
    func testMeetingStaysInItsChannel() {
        let app = launch("townall", ["-madein"])
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        for (words, more) in [("Quick bench", false), ("Long bench", true)] {
            if !any("channel-header").exists || !any("round-plus").isHittable {
                reachChip(app, "town-chip-garden-3f2a")
                any("town-chip-garden-3f2a").tap()
            }
            XCTAssertTrue(any("channel-header").waitForExistence(timeout: 8), "#Garden is not picked")
            any("round-plus").tap()
            turn(app, "plus-kind-meeting")
            any("plus-field").tap()
            any("plus-field").typeText(words)
            any("plus-anybody").tap()
            if more {
                any("plus-more").tap()
                XCTAssertTrue(app.navigationBars["New meeting"].waitForExistence(timeout: 8), "More… opened no form")
                app.navigationBars["New meeting"].buttons["Create"].tap()
            } else { any("plus-add").tap() }
            XCTAssertTrue(any("event-title").waitForExistence(timeout: 15), "\(words) did not open")
            sleep(1)
            XCTAssertTrue(app.staticTexts[words].firstMatch.exists, "another event opened than \(words)")
            XCTAssertEqual(any("event-title").value as? String, "garden-3f2a", "\(words) is not #Garden's")
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(any("round-plus").waitForExistence(timeout: 8))
            sleep(1)
        }
    }

    /// What Town takes as on show (docs/panes.md rule 11) is what stands on the screen: the app's
    /// own measures against the frames the system gives, with a message taller than the list, at
    /// the end and after each of some scrolls up.
    func testWhatIsOnShowInTown() {
        let app = launch("townall", ["tallrow", "-onshow"])
        let probe = app.descendants(matching: .any)["town-on-show"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 20), "the measures are not said")
        sleep(4) // the feed goes to its end while its rows are measured
        let chip = app.descendants(matching: .any)["town-chip-all"].firstMatch
        // the list's free height ends above the plus (its room is 76: the plus, 12 under it, 8 over it)
        let plus = app.descendants(matching: .any)["round-plus"].firstMatch
        XCTAssertTrue(chip.exists && plus.exists, "no chips or no plus")
        func measures() -> [String: [Int]] {
            var said = [String: [Int]]()
            for l in probe.label.split(separator: "\n") {
                let p = l.split(separator: "|").map(String.init)
                said[p[0]] = p.dropFirst().compactMap { Int($0) }
            }
            return said
        }
        // the offer of notifications lies over the list, under the chips: away with it
        let offer = app.buttons["Not now"].firstMatch
        if offer.waitForExistence(timeout: 3) { offer.tap() }
        sleep(2)
        XCTAssertEqual(measures()["Short one below"]?.last, 1, "the last message, at the end, is not seen")
        // the long one is folded: opened whole, then to the end again
        guard let more = hittable(app.buttons.matching(identifier: "show-more"), timeout: 5) else { return XCTFail("no Show more on the long message") }
        more.tap()
        sleep(1)
        for _ in 0..<12 where measures()["Short one below"] == nil { app.swipeUp(); sleep(1) }
        XCTAssertNotNil(measures()["Short one below"], "the end was not reached again")
        var tallAlone = false, compared = 0
        for step in 0..<14 {
            sleep(2) // still, and longer than a second
            let said = measures()
            let top = chip.frame.maxY, bottom = plus.frame.minY - 8
            guard let list = said["list"]?.first else { return XCTFail("step \(step): not measured: \(probe.label)") }
            XCTAssertEqual(Double(list), Double(bottom - top), accuracy: 40, "step \(step): the list's free height")
            for words in ["Short one above", "Tall one", "Short one below"] {
                let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-row' AND label CONTAINS %@", words)).firstMatch
                let f = row.exists ? row.frame : .zero
                let sight = max(0, min(f.maxY, bottom) - max(f.minY, top))
                let m = said[words] ?? [0, 0, 0, 0]
                guard m.count == 4 else { return XCTFail("step \(step): \(probe.label)") }
                XCTAssertEqual(Double(m[1]), Double(sight), accuracy: 40, "step \(step), \(words): in sight; frame \(f), said \(m)")
                compared += 1
                if words == "Tall one", m[0] > 2 * list, sight >= (bottom - top) - 5 {
                    XCTAssertEqual(m[2], 1, "step \(step): the tall one fills the list and is not on show")
                    XCTAssertEqual(m[3], 1, "step \(step): the tall one stood for a second and is not seen")
                    tallAlone = true
                }
                if words == "Short one below", sight == 0 { XCTAssertEqual(m[2], 0, "step \(step): below the list and on show") }
            }
            shot("57d-town-on-show-\(step)")
            if said["Short one above"] != nil { break }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
        }
        XCTAssertTrue(tallAlone, "the tall message never filled the list: nothing said about it")
        XCTAssertGreaterThan(compared, 6)
    }

    /// UI-94, UI-113: Today ends with Latest activity; the search of Messages comes
    /// when the list is pulled down.
    func testSearchComesWithAPull() {
        var app = launch("home")
        XCTAssertTrue(app.descendants(matching: .any)["today-belfry"].firstMatch.waitForExistence(timeout: 20))
        let latest = app.staticTexts["Latest activity"].firstMatch
        for _ in 0..<4 where !latest.exists { app.swipeUp() }
        XCTAssertTrue(latest.exists, "no Latest activity")
        shot("70a-today-latest")
        app.terminate()
        app = launch("messagestab")
        app.tabBars.buttons["Messages"].firstMatch.tap()
        sleep(2)
        for (tab, id) in [("Messages", "messages-search")] {
            XCTAssertFalse(app.textFields[id].exists, "\(tab) shows its search at once")
            shot("70c-\(id)-hidden")
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
            XCTAssertTrue(app.textFields[id].waitForExistence(timeout: 5), "\(tab): no search after a pull")
            shot("70d-\(id)-pulled")
        }
    }

    /// Where a tap on a short message lands, from its name down to its words, in Town and in a
    /// channel: the name opens the person, the words the thread (run 51711924977: a tap on the
    /// words opened the profile).
    func testATapOnTheWordsOpensTheThread() {
        for screen in ["townall", "town"] {
            for dy in [0.5, 0.65, 0.8, 0.92] {
                let app = launch(screen)
                let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-row' AND label CONTAINS %@", "read it tonight"))
                sleep(5)
                guard let row = hittable(rows, timeout: 15) else { XCTFail("\(screen): no message"); continue }
                waitStill(row)
                let f = row.frame
                shot("57f-\(screen)-\(Int(dy * 100))-before")
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: dy)).tap()
                let thread = app.navigationBars["Thread"].waitForExistence(timeout: 4)
                print("TAP \(screen) at \(dy) (y \(Int(f.minY + f.height * dy)) of \(Int(f.minY))…\(Int(f.maxY))): \(thread ? "the thread" : "something else")")
                shot("57f-\(screen)-\(Int(dy * 100))-after")
                if dy >= 0.65 { XCTAssertTrue(thread, "\(screen): a tap at \(dy) of the message did not open its thread") }
                app.terminate()
            }
        }
    }

    /// What keeps its own tap on a one-line message now that the row has a single gesture: the name
    /// and the picture (the person), a mention, a link; a hold opens the menu, on the name too.
    func testTheNameAMentionAndALinkKeepTheirTap() {
        // X in points from the row's text or face, Y as a part of the row's height
        func at(_ words: String, _ x: CGFloat, _ dy: CGFloat, _ name: String, hold: Bool = false) -> XCUIApplication? {
            let app = launch("town", ["taprows"])
            let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-row' AND label CONTAINS %@", words))
            guard let row = hittable(rows, timeout: 20) else { XCTFail("\(name): no message"); return nil }
            waitStill(row)
            let f = row.frame
            let p = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: f.minY + f.height * dy))
            shot("57g-\(name)-before")
            if hold { p.press(forDuration: 1.5) } else { p.tap() }
            sleep(3)
            shot("57g-\(name)-after")
            print("TAP \(name) at \(Int(x)), \(Int(f.minY + f.height * dy)) of \(f)")
            return app
        }
        func person(_ app: XCUIApplication?, _ who: String) -> Bool { app?.staticTexts["\(who)@demo.belfry.sh"].firstMatch.waitForExistence(timeout: 5) == true }
        XCTAssertTrue(person(at("has the key", 85, 0.25, "name"), "dev"), "a tap on the name did not open the person")
        XCTAssertTrue(person(at("has the key", 34, 0.4, "picture"), "dev"), "a tap on the picture did not open the person")
        XCTAssertTrue(person(at("has the key", 95, 0.8, "mention"), "ana"), "a tap on a mention did not open who it names")
        if let app = at("has one", 130, 0.8, "link") {
            // Safari comes to the front ("◀ Belfry" in its corner, run 51735093070)
            let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15), "a tap on a link did not open it")
            safari.terminate()
            app.terminate()
        }
        XCTAssertTrue(at("has the key", 200, 0.8, "holdwords", hold: true)?.buttons["Reply"].waitForExistence(timeout: 6) == true, "a hold on the words opened no menu")
        XCTAssertTrue(at("has the key", 85, 0.25, "holdname", hold: true)?.buttons["Reply"].waitForExistence(timeout: 6) == true, "a hold on the name opened no menu")
    }

    /// The ways in that had no test: a guest's, someone logged in but no member yet, a category's ＋.
    func testWaysInForGuestsAndNewcomers() {
        var app = XCUIApplication()
        app.launchArguments = ["-demo", "-guest", "home"]
        app.launch()
        XCTAssertTrue(app.buttons["guest-apply"].firstMatch.waitForExistence(timeout: 20), "a guest cannot apply")
        app.buttons["guest-apply"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Become a member"].firstMatch.waitForExistence(timeout: 8), "Apply opened no form")
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)
        shot("57d-guest-today")
        app.tabBars.buttons["Town"].firstMatch.tap()
        sleep(1)
        shot("57e-guest-town")
        reachChip(app, "all-channels")
        app.descendants(matching: .any)["all-channels"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "channels-row-")).firstMatch.waitForExistence(timeout: 8), "a guest has no channel in All channels")
        app.terminate()
        app = launch("homedenied")
        XCTAssertTrue(app.descendants(matching: .any)["almost-in"].firstMatch.waitForExistence(timeout: 15), "no Apply to join for someone who is not a member yet")
        app.terminate()
        app = launch("townall")
        reachChip(app, "all-channels")
        app.descendants(matching: .any)["all-channels"].firstMatch.tap()
        let add = app.descendants(matching: .any)["channels-new-life"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8), "a category has no ＋")
        add.tap()
        XCTAssertTrue(app.navigationBars["New channel"].firstMatch.waitForExistence(timeout: 8), "a category's ＋ opened nothing")
    }

    /// An event's four parts: each opens, and none has a field (the round plus writes).
    func testEventParts() {
        let app = launch("event")
        let parts = app.segmentedControls["event-parts"].firstMatch
        XCTAssertTrue(parts.waitForExistence(timeout: 15), "the event has no parts")
        shot("58a-event-chat")
        parts.buttons["Attendees"].tap()
        XCTAssertTrue(app.staticTexts["Hosts"].firstMatch.waitForExistence(timeout: 6), "Attendees shows no hosts")
        shot("58b-event-attendees")
        parts.buttons["Photos"].tap()
        XCTAssertTrue(app.staticTexts["5 photos"].firstMatch.waitForExistence(timeout: 6), "Photos shows none")
        shot("58c-event-photos")
        parts.buttons["Updates"].tap()
        XCTAssertTrue(app.staticTexts["No updates yet"].firstMatch.waitForExistence(timeout: 6), "Updates says nothing")
        XCTAssertTrue(app.descendants(matching: .any)["event-plus"].firstMatch.isHittable, "Updates has no plus")
        shot("58d-event-updates")
        parts.buttons["Chat"].tap()
        sleep(1)
        XCTAssertTrue(app.descendants(matching: .any)["event-plus"].firstMatch.isHittable, "Chat has no plus")
    }

    /// A link to one message of an event (SPEC 19.61): its page opens with the chat under the bar, at that
    /// message, and stays there. Then the finger still moves the chat.
    func testLinkToAMessageOfAnEvent() {
        linkToAMessage([], "")
        // a slow phone: the page gets its size only after the link was followed (run 53226027357)
        linkToAMessage(["-latepage"], "-slow")
    }

    private func linkToAMessage(_ more: [String], _ name: String) {
        let app = launch("eventmessage", more)
        let parts = app.segmentedControls["event-parts"].firstMatch
        XCTAssertTrue(parts.waitForExistence(timeout: 15), "the event did not open")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-row' AND label CONTAINS %@", "Who has the soldering iron")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the message is not in the chat")
        let end = app.windows.firstMatch.frame.maxY
        func onShow() -> Bool { row.isHittable && row.frame.minY >= parts.frame.maxY - 1 && row.frame.maxY <= end }
        let until = Date().addingTimeInterval(8)
        while !onShow() && Date() < until { usleep(300_000) }
        shot("58e-event-message-link" + name)
        XCTAssertTrue(onShow(), "the page is not at the message\(name): \(row.frame), the parts \(parts.frame)")
        guard onShow() else { return }
        XCTAssertLessThan(parts.frame.minY, 170, "the parts do not stand under the bar")
        sleep(1)
        let at = row.frame.minY
        sleep(4)
        XCTAssertEqual(row.frame.minY, at, accuracy: 2, "the chat moved away from the message")
        shot("58f-event-message-link-later" + name)
        row.swipeDown()
        sleep(1)
        XCTAssertTrue(!row.exists || row.frame.minY > at + 40, "the chat does not follow the finger")
    }

    /// UI-132: one bar for the five places: the name of the place at the very same spot, in Town
    /// also with a chip picked; the plus where something is made.
    func testOneBarForThePlaces() {
        let app = launch("home")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        var spot: CGPoint?
        func same(_ id: String) {
            XCTAssertTrue(any(id).waitForExistence(timeout: 15), "no \(id)")
            sleep(1)
            let f = any(id).frame
            if let s = spot {
                XCTAssertEqual(f.minX, s.x, accuracy: 1, "\(id) begins elsewhere")
                XCTAssertEqual(f.minY, s.y, accuracy: 1, "\(id) stands at another height")
            } else { spot = f.origin }
            XCTAssertTrue(any("today-account").exists, "\(id): no picture at the right")
        }
        let places = [("Today", "today-belfry"), ("Calendar", "calendar-title"), ("Messages", "messages-title"), ("Groups", "groups-title"), ("Town", "town-title")]
        // the same five in the dark first, for the eye only
        XCTAssertTrue(any("today-belfry").waitForExistence(timeout: 15))
        XCUIDevice.shared.appearance = .dark
        for (tab, _) in places {
            app.tabBars.buttons[tab].firstMatch.tap()
            sleep(2)
            if tab == "Town" { any("town-chip-all").tap(); sleep(2) } // (the demo opens on the town square)
            shot("80-dark-\(tab)")
        }
        XCUIDevice.shared.appearance = .light
        for (tab, id) in places {
            app.tabBars.buttons[tab].firstMatch.tap()
            sleep(2)
            if tab == "Town" { any("town-chip-all").tap(); sleep(2) }
            shot("80-place-\(tab)")
            same(id)
            XCTAssertEqual(any("round-plus").exists, tab != "Groups", "\(tab): the plus")
        }
        reachChip(app, "town-chip-garden-3f2a")
        any("town-chip-garden-3f2a").tap()
        sleep(1)
        shot("80-place-Town-garden")
        same("town-channel-title")
        any("channel-header").tap()
        sleep(1)
        shot("80-place-Town-garden-menu")
    }

    /// UI-137: the plus stands at the bottom right; spread, the card in front does not move; nothing in a card,
    /// or in a sheet opened from a row, can be pulled to refresh. (-f film=yes records it.)
    func testTheCardInFrontStays() {
        for (screen, tab) in [("home", "Today"), ("messages", "Messages"), ("townall", "Town")] {
            let app = launch(screen, ["-pullprobe"])
            func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
            XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15), "\(tab) has no plus")
            XCTAssertGreaterThan(any("round-plus").frame.midX, app.frame.midX, "\(tab): the plus is not at the right")
            any("round-plus").tap()
            let title = any("plus-title")
            XCTAssertTrue(title.waitForExistence(timeout: 6), "\(tab): the plus opened nothing")
            sleep(2)
            XCTAssertTrue(any("pull-none").exists, "\(tab): the card can be pulled to refresh")
            let at = title.frame
            title.tap()
            sleep(2)
            XCTAssertTrue(any("plus-kind-event").isHittable, "\(tab): the other cards are not shown")
            XCTAssertEqual(title.frame.minY, at.minY, accuracy: 0.5, "\(tab): the card in front moved")
            XCTAssertLessThan(any("plus-kind-event").frame.minY, at.minY, "\(tab): the others do not rise above it")
            shot("81m-spread-\(tab)")
            title.tap()
            sleep(2)
            XCTAssertEqual(title.frame.minY, at.minY, accuracy: 0.5, "\(tab): the card in front moved back")
            shot("81m-closed-\(tab)")
            // the clear room over the cards is outside them: a tap there closes the plus
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: at.midX, dy: at.minY - 70)).tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 5), "\(tab): a tap over the cards does not close the plus")
            // a swipe down on the card's title closes it too; a short pull doesn't
            any("round-plus").tap()
            XCTAssertTrue(title.waitForExistence(timeout: 6))
            sleep(1)
            let c = title.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
            c.press(forDuration: 0.1, thenDragTo: c.withOffset(CGVector(dx: 0, dy: 24)), withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
            XCTAssertTrue(title.exists, "\(tab): a short pull closed the plus")
            XCTAssertEqual(title.frame.minY, at.minY, accuracy: 1, "\(tab): it did not spring back")
            XCTAssertFalse(any("plus-kind-event").isHittable, "\(tab): a pull spread the cards")
            c.press(forDuration: 0.1, thenDragTo: c.withOffset(CGVector(dx: 0, dy: 160)))
            XCTAssertTrue(title.waitForNonExistence(timeout: 5), "\(tab): a swipe down does not close the plus")
            if screen == "home" {
                // Send stands where the plus was: two quick taps on the plus send no draft
                any("round-plus").tap()
                XCTAssertTrue(any("plus-field").waitForExistence(timeout: 6))
                sleep(1)
                any("plus-field").tap()
                any("plus-field").typeText("Only a draft")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
                XCTAssertTrue(title.waitForNonExistence(timeout: 5))
                sleep(1)
                any("round-plus").doubleTap()
                sleep(3)
                XCTAssertTrue(any("plus-field").exists, "two quick taps closed the plus or sent the draft")
                XCTAssertTrue(((any("plus-field").value as? String) ?? "").contains("Only a draft"), "two quick taps on the plus sent the draft")
            }
            app.terminate()
        }
    }

    /// What the system's sheet did by itself: the keyboard, a turned phone, the largest text, VoiceOver kept
    /// inside, and the words kept however the card goes.
    func testThePlusOverTheScreen() {
        var app = launch("calendar")
        defer { XCUIDevice.shared.orientation = .portrait }
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func plus(_ field: String) {
            XCTAssertTrue(any("round-plus").waitForExistence(timeout: 20), "no plus")
            any("round-plus").tap()
            XCTAssertTrue(any(field).waitForExistence(timeout: 6), "the plus opened nothing")
            sleep(1)
        }
        /// The card is whole: its title on the screen, its button too and over the keyboard, its field not squeezed away.
        func whole(_ when: String) {
            XCTAssertGreaterThanOrEqual(any("plus-title").frame.minY, app.frame.minY - 1, "\(when): the title is off the screen")
            XCTAssertTrue(any("plus-title").isHittable, "\(when): the title is covered")
            XCTAssertTrue(any("plus-add").isHittable, "\(when): the button is covered")
            XCTAssertTrue(any("plus-field").isHittable, "\(when): the field is covered")
            if app.keyboards.firstMatch.exists { XCTAssertLessThanOrEqual(any("plus-add").frame.maxY, app.keyboards.firstMatch.frame.minY + 1, "\(when): the button is under the keyboard") }
        }
        // the tallest card, with the keyboard; VoiceOver sees nothing under it
        plus("plus-url")
        XCTAssertFalse(any("round-plus").exists, "what is under the card can be reached")
        any("plus-new-event").tap()
        XCTAssertTrue(any("plus-field").waitForExistence(timeout: 5))
        any("plus-field").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6), "no keyboard")
        sleep(1)
        whole("the keyboard up")
        shot("81n-keyboard")
        any("plus-field").typeText("Only a draft")
        // however it goes, the words stay
        func kept(_ how: String) {
            XCTAssertTrue(any("plus-title").waitForNonExistence(timeout: 5), "\(how) does not close the plus")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "\(how): the keyboard stayed")
            plus("plus-field")
            XCTAssertTrue(((any("plus-field").value as? String) ?? "").contains("Only a draft"), "\(how): the words are gone")
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09)).tap()
        kept("a tap outside")
        let c = any("plus-title").coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        c.press(forDuration: 0.1, thenDragTo: c.withOffset(CGVector(dx: 0, dy: 160)))
        kept("a swipe down")
        // a turned phone
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        whole("turned")
        shot("81n-turned")
        any("plus-field").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        sleep(1)
        whole("turned, the keyboard up")
        shot("81n-turned-keyboard")
        any("plus-title").tap()
        sleep(2)
        for k in ["todo", "meeting", "message"] { XCTAssertTrue(any("plus-kind-" + k).isHittable, "turned: \(k) can't be tapped") }
        shot("81n-turned-spread")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        app.terminate()
        // the largest text
        app = launch("calendar", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        plus("plus-url")
        shot("81n-largest-address")
        any("plus-new-event").tap()
        XCTAssertTrue(any("plus-field").waitForExistence(timeout: 5))
        sleep(1)
        whole("the largest text")
        shot("81n-largest")
        let long = any("plus-length")
        XCTAssertTrue(long.exists, "the largest text: no length")
        XCTAssertLessThanOrEqual(long.frame.maxX, app.frame.maxX - 16, "the largest text: the length is cut at the card's edge")
        let from = any("plus-field").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -130)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        shot("81n-largest-length")
        any("plus-title").tap()
        sleep(2)
        for k in ["todo", "meeting", "message"] { XCTAssertTrue(any("plus-kind-" + k).isHittable, "the largest text: \(k) can't be tapped") }
        shot("81n-largest-spread")
        app.terminate()
        // a notification tapped meanwhile opens its channel; the card goes, the words stay
        app = launch("home", ["-pushlater"])
        plus("plus-field")
        any("plus-field").tap()
        any("plus-field").typeText("Only a draft")
        XCTAssertTrue(any("plus-title").waitForNonExistence(timeout: 50), "a notification opens something, and the plus stays over it")
        XCTAssertTrue(any("channel-header").waitForExistence(timeout: 8), "the notification opened nothing")
        sleep(1)
        shot("81n-notification")
        app.tabBars.buttons["Today"].firstMatch.tap()
        plus("plus-field")
        XCTAssertTrue(((any("plus-field").value as? String) ?? "").contains("Only a draft"), "a notification took the words")
    }

    /// The same card on an iPad (-f device="iPad"), upright and turned; on an iPhone it passes too.
    func testThePlusOnAnIPad() {
        let app = launch("messages")
        defer { XCUIDevice.shared.orientation = .portrait }
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("round-plus").waitForExistence(timeout: 20), "no plus")
        shot("81p-ipad-screen")
        any("round-plus").tap()
        XCTAssertTrue(any("plus-title").waitForExistence(timeout: 6), "the plus opened nothing")
        sleep(1)
        shot("81p-ipad")
        XCTAssertLessThanOrEqual(any("plus-title").frame.width, 561, "the card is as wide as the screen")
        any("plus-title").tap()
        sleep(1)
        XCTAssertTrue(any("plus-kind-event").isHittable)
        shot("81p-ipad-spread")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertTrue(any("plus-title").isHittable)
        shot("81p-ipad-turned")
    }

    /// UI-143: the card opens with the cursor in its first field; changing cards keeps the keyboard up, never down
    /// in between, and what is typed goes into the new card's first field.
    func testTheCursorFollowsTheCard() {
        for (screen, from, to) in [("home", "Today", ["meeting", "event", "message", "todo"]), ("townall", "Town", ["todo", "message", "event", "todo"])] {
            let app = launch(screen, ["-pullprobe"])
            func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
            XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15))
            any("round-plus").tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6), "\(from): the card opens without the keyboard")
            sleep(1)
            XCTAssertTrue(any("keyboard-hides-0").exists, "\(from): the keyboard went down while the card came up")
            shot("81q-\(from)-0-open")
            let bottom = any("plus-title").frame
            for (i, k) in to.enumerated() {
                any("plus-title").tap()
                usleep(600_000)
                any("plus-kind-" + k).tap()
                sleep(1)
                XCTAssertTrue(app.keyboards.firstMatch.exists, "\(from) → \(k): the keyboard is gone")
                XCTAssertTrue(any("keyboard-hides-0").exists, "\(from) → \(k): the keyboard went down in between")
                app.typeText("\(i)")
                sleep(1)
                let field = k == "message" && screen == "townall" ? any("composer-field") : any("plus-field").exists ? any("plus-field") : any("plus-url")
                XCTAssertTrue(((field.value as? String) ?? "").contains("\(i)"), "\(from) → \(k): what is typed goes elsewhere: \(field.value ?? "")")
                shot("81q-\(from)-\(i + 1)-\(k)")
            }
            XCTAssertGreaterThan(bottom.width, 0)
            app.terminate()
        }
        // inside one card: from the address to the event's words, and when nothing was found on the page
        do {
            let app = launch("calendar", ["-pullprobe"])
            func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
            func open() {
                XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15))
                any("round-plus").tap()
                XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6), "the event's card opens without the keyboard")
                sleep(1)
            }
            open()
            any("plus-new-event").tap()
            sleep(1)
            XCTAssertTrue(any("keyboard-hides-0").exists, "Create a new event: the keyboard went down")
            app.typeText("8")
            XCTAssertEqual(any("plus-field").value as? String, "8", "Create a new event: what is typed goes elsewhere")
            app.typeText(XCUIKeyboardKey.delete.rawValue)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09)).tap()
            sleep(2)
            open()
            app.typeText("nothing.example/page")
            any("plus-add").tap()
            XCTAssertTrue(any("plus-said").waitForExistence(timeout: 8))
            sleep(1)
            XCTAssertTrue(any("keyboard-hides-0").exists, "nothing found on the page: the keyboard went down")
            app.typeText("9")
            XCTAssertEqual(any("plus-field").value as? String, "9", "nothing found: what is typed goes elsewhere")
            any("plus-another").tap()
            sleep(1)
            XCTAssertTrue(any("keyboard-hides-0").exists, "Another page: the keyboard went down")
            app.terminate()
        }
        // the event's own plus (an event I host: a message, an update, a to-do)
        do {
            let app = launch("eventhost", ["-pullprobe"])
            func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
            XCTAssertTrue(any("event-plus").waitForExistence(timeout: 20), "the event has no plus")
            any("event-plus").tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6), "the event's plus opens without the keyboard")
            sleep(1)
            for (i, k) in ["update", "todo", "message"].enumerated() {
                any("plus-title").tap()
                usleep(600_000)
                any("event-plus-" + k).tap()
                sleep(1)
                XCTAssertTrue(any("keyboard-hides-0").exists, "event → \(k): the keyboard went down in between")
                app.typeText("\(i)")
                sleep(1)
                XCTAssertTrue(((any("composer-field").value as? String) ?? "").contains("\(i)"), "event → \(k): what is typed goes elsewhere")
                shot("81q-event-\(k)")
            }
            app.terminate()
        }
        // a field that does not take the cursor by itself is given it, and the keyboard stays all along
        do {
            let app = launch("home", ["-deaffield", "-pullprobe"])
            func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
            XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15))
            any("round-plus").tap()
            XCTAssertTrue(any("plus-title").waitForExistence(timeout: 6))
            sleep(1)
            any("plus-title").tap()
            usleep(600_000)
            any("plus-kind-meeting").tap()
            sleep(3)
            XCTAssertTrue(any("keyboard-hides-0").exists, "the keyboard went down before the field had the cursor")
            app.typeText("5")
            XCTAssertEqual(any("plus-field").value as? String, "5", "what is typed is seen nowhere")
            app.terminate()
        }
        // no field at all to take it: nobody types into nothing, the keyboard goes
        do {
            let app = launch("home", ["-deaffield", "-nofield"])
            func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
            XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15))
            any("round-plus").tap()
            XCTAssertTrue(any("plus-title").waitForExistence(timeout: 6))
            sleep(1)
            any("plus-title").tap()
            usleep(600_000)
            any("plus-kind-meeting").tap()
            sleep(3)
            XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard stays, and what is typed is seen nowhere")
            any("plus-field").tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "a tap on the field brings no keyboard")
            app.typeText("7")
            XCTAssertEqual(any("plus-field").value as? String, "7")
            app.terminate()
        }
        // the largest text: the keyboard may go while the names are spread, and is back with the card picked
        let app = launch("home", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15))
        any("round-plus").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6), "the largest text: no keyboard")
        sleep(1)
        any("plus-title").tap()
        sleep(1)
        any("plus-kind-meeting").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the largest text: the keyboard does not come back with the card")
        sleep(1)
        shot("81q-largest-meeting")
        XCTAssertTrue(any("plus-more").isHittable, "the largest text: More… cannot be reached")
        // (on the card itself: the middle of the screen is the keyboard's edge here, nothing moved)
        let from = any("plus-field").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for _ in 0..<4 where !any("plus-note").isHittable { from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -180))); sleep(1) }
        XCTAssertTrue(any("plus-note").isHittable, "the largest text: the line under the card cannot be read")
        shot("81q-largest-meeting-end")
    }

    /// Return in the address field of an event's card asks for the page as Next does: the keyboard stays meanwhile.
    func testReturnInTheAddress() {
        let app = launch("calendar", ["-pullprobe"])
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15))
        any("round-plus").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 25), "no keyboard") // (the first keyboard of a machine just started took 8 s: run 53310289910)
        sleep(1)
        app.typeText("nothing.example/page\n")
        XCTAssertTrue(any("plus-said").waitForExistence(timeout: 8), "Return does not ask for the page")
        sleep(1)
        shot("81r-return")
        XCTAssertTrue(any("keyboard-hides-0").exists, "Return: the keyboard went down")
        app.typeText("3")
        XCTAssertEqual(any("plus-field").value as? String, "3", "Return: what is typed goes elsewhere")
    }

    /// EV-122: the round plus: a to-do from Today, what was typed stays when the kind changes and
    /// when it is closed; an event from Calendar opens once made; a message goes to one person.
    func testRoundPlus() {
        var app = launch("home")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func plus(_ field: String = "plus-field") { XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15), "no plus"); any("round-plus").tap(); XCTAssertTrue(any(field).waitForExistence(timeout: 6), "the plus opened nothing") }
        plus()
        sleep(1)
        shot("81a-plus-todo")
        any("plus-title").tap()
        sleep(1)
        XCTAssertTrue(any("plus-kind-event").exists && any("plus-kind-meeting").exists && any("plus-kind-message").exists, "the other types are not shown")
        shot("81a-plus-spread")
        any("plus-title").tap()
        sleep(1)
        any("plus-field").tap()
        any("plus-field").typeText("Water the plants")
        sleep(1)
        shot("81b-plus-typed")
        // More… takes all of it along; cancelled, the words are still in the plus
        turn(app, "plus-kind-event")
        any("plus-where").tap()
        any("plus-where").typeText("The garden")
        any("plus-more").tap()
        XCTAssertTrue(app.navigationBars["New event"].firstMatch.waitForExistence(timeout: 8), "More… opened no form")
        sleep(1)
        shot("81b-plus-more")
        func holds(_ v: String) -> Bool { app.descendants(matching: .any).matching(NSPredicate(format: "value == %@", v)).firstMatch.exists }
        XCTAssertTrue(holds("Water the plants"), "the form lost the words")
        XCTAssertTrue(holds("The garden"), "the form lost the place")
        app.navigationBars["New event"].buttons["Cancel"].tap()
        sleep(1)
        plus()
        for k in ["event", "meeting", "message", "todo"] {
            turn(app, "plus-kind-" + k)
            sleep(1)
            shot("81c-plus-" + k)
        }
        XCTAssertTrue(((any("plus-field").value as? String) ?? "").contains("Water the plants"), "the words went with the kind")
        any("plus-add").tap()
        XCTAssertTrue(app.staticTexts["Water the plants"].firstMatch.waitForExistence(timeout: 8), "the to-do is not on Today")
        app.tabBars.buttons["Calendar"].firstMatch.tap()
        plus("plus-url")
        any("plus-new-event").tap()
        XCTAssertTrue(any("plus-field").waitForExistence(timeout: 6), "no event to fill in")
        any("plus-field").tap()
        any("plus-field").typeText("Soup on the square")
        any("plus-add").tap()
        XCTAssertTrue(app.descendants(matching: .any)["event-parts"].firstMatch.waitForExistence(timeout: 12), "the new event did not open")
        sleep(1)
        shot("81d-plus-event-made")
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["Messages"].firstMatch.tap()
        plus()
        // never off, and a message to nobody goes nowhere: it says what is missing
        any("plus-field").tap()
        any("plus-field").typeText("Hi. ")
        any("plus-add").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "Choose who it is for.")).firstMatch.waitForExistence(timeout: 4), "a message to nobody says nothing")
        XCTAssertTrue(any("plus-field").exists, "a message to nobody was sent")
        any("plus-person").tap()
        any("plus-field").tap()
        any("plus-field").typeText("Are you coming")
        any("plus-add").tap()
        XCTAssertTrue(any("dm-attach").waitForExistence(timeout: 10), "the conversation did not open")
        shot("81e-plus-message-sent")
        // the card with large text, for the eye: the largest ordinary size, and an accessibility one
        for (name, size) in [("xxxl", "UICTContentSizeCategoryXXXL"), ("ax2", "UICTContentSizeCategoryAccessibilityL")] {
            app.terminate()
            app = launch("home", ["-UIPreferredContentSizeCategoryName", size])
            plus()
            turn(app, "plus-kind-event")
            // (words typed before are an event's name: no address is asked for then)
            if any("plus-new-event").waitForExistence(timeout: 3) { shot("81f-plus-address-\(name)"); any("plus-new-event").tap() }
            any("plus-field").tap()
            any("plus-field").typeText("Soup")
            sleep(1)
            shot("81f-plus-\(name)")
        }
    }

    /// EV-121: the row of days goes along with the list, and nothing is chosen by it: pulled down again, the
    /// list still begins today.
    func testRowOfDaysFollowsTheList() {
        let app = launch("calendar", ["-longcalendar"])
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        // on the list: the row of days and the chips over it stay where they are
        func drag(_ from: CGFloat, _ to: CGFloat) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: from)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: to)))
        }
        XCTAssertTrue(any("day-today").waitForExistence(timeout: 15), "Calendar has no row of days")
        XCTAssertTrue(any("day-today").isSelected, "today is not the day it begins with")
        let y = any("day-today").frame.minY
        for _ in 0..<3 { drag(0.8, 0.45) }
        sleep(2)
        shot("57f-days-along")
        XCTAssertTrue(any("days-today").exists, "the row did not go along with the list")
        let on = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'day-' AND selected == true")).firstMatch
        XCTAssertTrue(on.waitForExistence(timeout: 5), "no day of the row is the list's")
        if on.exists {
            XCTAssertNotEqual(on.identifier, "day-today", "the list's day is still today")
            XCTAssertEqual(on.frame.minY, y, accuracy: 0.5, "the row moved up or down")
            XCTAssertTrue(on.frame.minX >= -1 && on.frame.maxX <= app.frame.maxX + 1, "the list's day is not on show")
        }
        for _ in 0..<5 { drag(0.5, 0.85) }
        sleep(2)
        shot("57g-days-back-at-today")
        XCTAssertTrue(any("day-today").isSelected, "back at its top, the list does not begin today")
        XCTAssertFalse(any("days-today").exists, "the row did not come back")
    }

    /// EV-122: an event from its web page: a page with nothing on it is filled in by hand; one that says
    /// everything is shown first, goes into the form with Edit details, and is added with one tap.
    func testEventFromItsPage() {
        let app = launch("calendar")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func holds(_ v: String) -> Bool { app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS %@", v)).firstMatch.waitForExistence(timeout: 4) }
        func ask(_ address: String) {
            XCTAssertTrue(any("round-plus").waitForExistence(timeout: 15), "no plus")
            any("round-plus").tap()
            XCTAssertTrue(any("plus-url").waitForExistence(timeout: 6), "no address is asked for")
            XCTAssertFalse(any("plus-add").isEnabled, "Next without an address")
            any("plus-url").tap()
            any("plus-url").typeText(address)
            sleep(1)
        }
        ask("nothing.example/page")
        shot("81g-plus-address")
        any("plus-add").tap()
        XCTAssertTrue(any("plus-said").waitForExistence(timeout: 8), "nothing says that the page gave nothing")
        XCTAssertTrue(any("plus-field").exists, "it can't be filled in by hand")
        sleep(1)
        shot("81h-plus-by-hand")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        sleep(2)
        ask("fair.example/spring")
        any("plus-add").tap()
        XCTAssertTrue(any("plus-found").waitForExistence(timeout: 8), "the event of the page is not shown")
        XCTAssertTrue(any("plus-online").exists, "nothing says that the online event's link is missing")
        sleep(1)
        shot("81i-plus-found")
        any("plus-more").tap()
        XCTAssertTrue(app.navigationBars["New event"].firstMatch.waitForExistence(timeout: 8), "Edit details opened no form")
        XCTAssertTrue(holds("Spring fair"), "the form has not the page's title")
        XCTAssertTrue(holds("fair.example/spring"), "the form has not the page's address")
        XCTAssertTrue(holds("Market square 1"), "the form has not the page's place")
        sleep(1)
        shot("81j-plus-found-form")
        app.navigationBars["New event"].buttons["Cancel"].tap()
        sleep(2)
        ask("fair.example/spring")
        any("plus-add").tap()
        XCTAssertTrue(any("plus-found").waitForExistence(timeout: 8))
        any("plus-add").tap()
        XCTAssertTrue(any("event-parts").waitForExistence(timeout: 12), "the added event did not open")
        sleep(1)
        shot("81k-plus-found-added")
        XCTAssertTrue(app.staticTexts["Spring fair"].firstMatch.exists, "another event opened")
        // a page without a date: its name waits in the plus together with the page
        app.navigationBars.buttons.firstMatch.tap()
        sleep(1)
        ask("fair.example/soon")
        any("plus-add").tap()
        XCTAssertTrue(any("plus-from").waitForExistence(timeout: 8), "the page is not named")
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        sleep(2)
        any("round-plus").tap()
        XCTAssertTrue(any("plus-from").waitForExistence(timeout: 6), "the name came back without its page")
        XCTAssertTrue(holds("Seed swap"), "the name did not come back")
        sleep(1)
        shot("81l-plus-name-and-page")
    }

    /// EV-121: a tapped day has its heading, and what can be made for it when nothing is on; the row
    /// moves back to earlier days; Today brings it back.
    func testRowOfDays() {
        let app = launch("calendar")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("day-today").waitForExistence(timeout: 15), "Calendar has no row of days")
        XCTAssertTrue(any("day-today").isHittable, "the row does not begin at today")
        XCTAssertFalse(any("days-today").exists, "Today is offered while the row stands at today")
        shot("57a-days")
        var empty = false
        for i in 1...6 where !empty {
            any("day-\(i)").tap()
            sleep(1)
            empty = any("day-add-event").exists
        }
        XCTAssertTrue(empty, "no day of this week offers to add an event")
        XCTAssertTrue(any("day-today").isHittable, "the row moved when a day was tapped")
        XCTAssertTrue(any("day-heading").exists, "the chosen day has no heading")
        // Town opened first with a channel picked: its name as high as Calendar's
        let calendar = any("calendar-title").frame.minY
        app.tabBars.buttons["Town"].firstMatch.tap()
        XCTAssertTrue(any("town-channel-title").waitForExistence(timeout: 8), "Town did not open with a channel")
        sleep(1)
        XCTAssertEqual(any("town-channel-title").frame.minY, calendar, accuracy: 1, "Town's bar stands higher than Calendar's")
        shot("57e-town-first")
        app.tabBars.buttons["Calendar"].firstMatch.tap()
        XCTAssertTrue(any("day-3").waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["Later"].firstMatch.exists, "a heading still says Later")
        // up and down the row stays where it is
        let high = any("day-3").frame.minY
        any("day-3").swipeUp()
        any("day-3").swipeDown()
        sleep(1)
        XCTAssertEqual(any("day-3").frame.minY, high, accuracy: 0.5, "the row of days moves up or down")
        shot("57b-days-picked")
        any("day-add-event").tap()
        XCTAssertTrue(any("plus-url").waitForExistence(timeout: 6), "Add an event opened nothing")
        shot("57c-days-new-event")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(any("day-3").waitForExistence(timeout: 6))
        any("day-3").swipeRight()
        sleep(2)
        XCTAssertFalse(any("day-add-event").exists, "a day that is over offers to add an event")
        XCTAssertTrue(any("days-today").exists, "no way back to today")
        shot("57d-days-back")
        any("days-today").tap()
        sleep(2)
        XCTAssertTrue(any("day-today").isHittable, "Today did not bring the row back")
        XCTAssertFalse(any("days-today").exists)
        // a month ahead, for the eye
        for _ in 0..<5 { any("calendar-title").coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 330, dy: 155)).press(forDuration: 0.05, thenDragTo: any("calendar-title").coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 10, dy: 155))) }
        sleep(2)
        shot("57f-days-ahead")
    }

    /// A conversation with the keyboard up: the field stands over it.
    func testConversationTyping() {
        let app = launch("conversation")
        let field = app.descendants(matching: .any)["dm-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "the conversation has no field")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "no keyboard")
        sleep(1)
        XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY + 1, "the keyboard covers the field")
        shot("08c-conversation-keyboard")
    }

    /// UI-117: the places open on all communities; a row says whose it is and since when it is known; one
    /// community picked shows that one alone; Town is always one.
    func testAllCommunities() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-all", "-screen", "home"]
        app.launch()
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func says(_ t: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", t)).firstMatch }
        XCTAssertTrue(any("today-belfry").waitForExistence(timeout: 20))
        XCTAssertTrue(any("today-belfry").label.contains("All communities"), "Today does not open on all communities")
        XCTAssertTrue(says("Order the birch plywood").waitForExistence(timeout: 10), "another community's to-do is not on Today")
        shot("58-all-today")
        app.swipeUp()
        sleep(1)
        shot("58-all-today-more")
        for (tab, id, row) in [("Calendar", "calendar-title", "Open workshop night"), ("Messages", "messages-title", "Tomas Reed"), ("Groups", "groups-title", "Lathe group")] {
            app.tabBars.buttons[tab].firstMatch.tap()
            XCTAssertTrue(any(id).waitForExistence(timeout: 8))
            XCTAssertTrue(any(id).label.contains("All communities"), "\(tab) does not open on all communities")
            for _ in 0..<4 where !(says(row).exists && says(row).isHittable) { app.swipeUp() }
            XCTAssertTrue(says(row).exists, "\(row) is not in \(tab)")
            // MSG-118: Messages never says which community a conversation is in
            if tab == "Messages" { XCTAssertFalse(says(row).label.contains("Hillside"), "a row of Messages names a community: \(says(row).label)") }
            else { XCTAssertTrue(says(row).label.contains("as of"), "\(row) does not say since when it is known: \(says(row).label)") }
            sleep(1)
            shot("58-all-" + tab.lowercased())
        }
        app.tabBars.buttons["Town"].firstMatch.tap()
        // (a tap on Town opens it with the Town square picked)
        let town = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", ["town-title", "town-channel-title"])).firstMatch
        XCTAssertTrue(town.waitForExistence(timeout: 8))
        XCTAssertFalse(town.label.contains("All communities"), "Town is not one community's")
        app.tabBars.buttons["Messages"].firstMatch.tap()
        any("messages-title").tap()
        XCTAssertTrue(any("switch-all").waitForExistence(timeout: 6), "the menu has no All communities")
        sleep(1)
        shot("58-all-menu")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "sam@demo.belfry.sh")).firstMatch.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: says("Tomas Reed"))
        wait(for: [gone], timeout: 8)
        XCTAssertFalse(any("messages-title").label.contains("All communities"), "one community picked, and Messages still says all")
        sleep(1)
        shot("58-all-one")
        // the conversation says which community one writes in: its row didn't
        app.staticTexts["Lina Moreau"].firstMatch.tap()
        XCTAssertTrue(any("writes-in").waitForExistence(timeout: 8), "the conversation does not say which community it is in")
        sleep(1)
        shot("58-all-conversation")
        app.navigationBars.buttons.firstMatch.tap()
        sleep(1)
        // each place keeps its own choice, as on the web
        app.tabBars.buttons["Groups"].firstMatch.tap()
        XCTAssertTrue(any("groups-title").waitForExistence(timeout: 8))
        XCTAssertTrue(any("groups-title").label.contains("All communities"), "what was picked in Messages changed Groups")
    }

    /// Every row of the old ☰ has another way in that is always there (panes version).
    func testEveryPlaceWithoutTheMenu() {
        func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func reach(_ app: XCUIApplication, _ id: String) -> XCUIElement {
            let e = any(app, id)
            for _ in 0..<6 where !(e.exists && e.isHittable) { app.swipeUp() }
            return e
        }
        var app = launch("town")
        XCTAssertTrue(any(app, "all-channels").waitForExistence(timeout: 15), "Town has no All channels")
        reachChip(app, "all-channels")
        any(app, "all-channels").tap()
        for id in ["channels-search", "channels-charter", "channels-add", "channels-row-general"] {
            XCTAssertTrue(any(app, id).waitForExistence(timeout: 6), "All channels has no \(id)")
        }
        // Xavier, 31 Dec: contacts are for choosing somebody, never a place of their own
        XCTAssertFalse(any(app, "channels-contacts").exists, "All channels still has Contacts")
        shot("56a-all-channels")
        XCTAssertTrue(reach(app, "channels-archived").exists, "All channels has no Archived")
        for _ in 0..<6 where !any(app, "channels-search").isHittable { app.swipeDown() }
        any(app, "channels-search").tap()
        any(app, "channels-search").typeText("ladder")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "long ladder")).firstMatch.waitForExistence(timeout: 6), "All channels finds no message")
        shot("56a-all-channels-search")
        app.terminate()
        app = launch("home")
        XCTAssertTrue(any(app, "today-account").waitForExistence(timeout: 15), "Today has no picture")
        XCTAssertFalse(any(app, "today-search").exists, "Today still has a Search")
        shot("56b-today")
        XCTAssertTrue(reach(app, "home-mentions").exists, "Today has no All mentions")
        any(app, "today-account").tap()
        // UI-112: my picture opens my profile, its gear the settings, and there my other accounts
        XCTAssertTrue(app.staticTexts["sam@demo.belfry.sh"].firstMatch.waitForExistence(timeout: 6), "my picture did not open my profile")
        shot("56c-my-profile")
        any(app, "profile-settings").tap()
        XCTAssertTrue(any(app, "me-belfry-settings").waitForExistence(timeout: 6), "a steward has no way to the belfry's settings")
        shot("56c-settings")
        XCTAssertTrue(reach(app, "me-accounts").exists, "the settings have no Accounts")
        reach(app, "me-sent").tap()
        XCTAssertTrue(app.navigationBars["Sent to the belfry"].waitForExistence(timeout: 6), "what was sent did not open")
        shot("56c-sent")
        app.terminate()
        app = launch("messagestab")
        app.tabBars.buttons["Messages"].firstMatch.tap()
        XCTAssertTrue(any(app, "notes-row").waitForExistence(timeout: 10), "no Notes to myself in Messages")
        XCTAssertFalse(any(app, "messages-filter-groups").exists, "Messages still has a chip for groups")
        XCTAssertFalse(app.staticTexts["Garden crew"].firstMatch.exists, "a group among the conversations")
        shot("56d-messages")
        app.tabBars.buttons["Groups"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Garden crew"].firstMatch.waitForExistence(timeout: 6), "Groups has no group")
        shot("56e-groups")
    }

    /// A guest has three places: Today, Calendar, Town.
    func testGuestTabBar() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-guest", "home"]
        app.launch()
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 20), "no system tab bar")
        sleep(3)
        shot("75e-guest-bar")
        for t in ["Today", "Calendar", "Town"] { XCTAssertTrue(bar.buttons[t].firstMatch.exists, "a guest has no \(t)") }
        for t in ["Messages", "Groups"] { XCTAssertFalse(bar.buttons[t].firstMatch.exists, "a guest has \(t)") }
    }

    /// The bar is the system's: every place opens by its tab, comes back as it was left, a pushed
    /// screen covers the bar, and the menu opens and closes around it.
    func testNativeTabBar() {
        let app = launch("home")
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 15), "no system tab bar")
        for t in ["Calendar", "Messages", "Groups", "Town", "Today"] {
            bar.buttons[t].firstMatch.tap()
            sleep(1)
            XCTAssertTrue(bar.buttons[t].firstMatch.isSelected, "\(t) is not the selected place")
            shot("75-tab-\(t.lowercased())")
        }
        XCTAssertFalse(bar.buttons["Contacts"].exists, "Contacts still has a tab")
        // nothing slides in from the left edge any more
        // (at a heading: a to-do's row has swipes of its own, and the next tap only closes them)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.19)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.19)))
        sleep(1)
        bar.buttons["Messages"].firstMatch.tap()
        sleep(1)
        XCTAssertTrue(bar.buttons["Messages"].firstMatch.isSelected, "the bar does not answer after a swipe from the edge")
        // a conversation covers the bar
        let row = app.staticTexts["Lina Moreau"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6), "no conversation to open")
        row.tap()
        sleep(2)
        shot("75c-conversation-covers-bar")
        XCTAssertFalse(bar.exists && bar.isHittable, "the bar shows over a conversation")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 6), "the bar did not come back")
        shot("75d-back-on-messages")
    }

    /// Town, tapped from Today, opens its channel on the latest messages at once (Xavier,
    /// 2026-12-03: a blank page until a finger moved it). A long channel of uneven rows; the
    /// picture is taken right after the tap, then the last message must be on screen.
    func testTownOpensAtEnd() {
        let app = launch("longfeedhome")
        let town = app.tabBars.buttons["Town"].firstMatch
        XCTAssertTrue(town.waitForExistence(timeout: 10), "no Town tab")
        town.tap()
        usleep(600_000)
        shot("212-town-open")
        let end = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-row' AND label CONTAINS %@", "The end"))
        XCTAssertNotNil(hittable(end, timeout: 3), "Town opened without its last message on screen")
        sleep(2)
        shot("212b-town-open-later")
    }

    /// A thread with a long first message: its header stays inside the bar, and typing "@" in its
    /// composer (the picker opens over it) leaves the last reply on screen: the thread went blank
    /// (Xavier's recording, 2026-12-07).
    func testThreadMention() {
        let app = launch("threadlong")
        func any(_ words: String) -> XCUIElementQuery { app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)) }
        // "Last reply here" is only in the thread. A test's first launch may not open it by itself:
        // then tap its line in the channel, as a person does.
        let last = any("Last reply here")
        if hittable(last, timeout: 4) == nil {
            shot("17a-thread-before")
            if let l = hittable(any("8 replies"), timeout: 8) { l.tap() }
        }
        let opened = hittable(last, timeout: 8) != nil
        shot("17a-thread-open")
        XCTAssertTrue(opened, "the thread did not open with its last reply on screen")
        // the header's title: the mention as a name, inside the bar
        let screen = app.windows.firstMatch.frame
        let titles = any("@Ana Silva change")
        var top = [String]()
        var header: XCUIElement?
        for k in 0..<min(titles.count, 8) {
            let e = titles.element(boundBy: k)
            guard e.exists else { continue }
            top.append("\(e.elementType.rawValue) \(Int(e.frame.minX)),\(Int(e.frame.minY)) \(Int(e.frame.width))x\(Int(e.frame.height))")
            if e.frame.midY < 130, e.frame.height < 60 { header = e }
        }
        if let header {
            XCTAssertTrue(header.frame.minX >= 44 && header.frame.maxX <= screen.width - 8, "the header is wider than its bar: \(header.frame) in \(screen.width)")
        } else {
            XCTFail("no header naming the mention; elements with its words: \(top.joined(separator: " | "))")
        }
        let field = app.descendants(matching: .any).matching(identifier: "composer-field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        sleep(1)
        shot("17b-thread-keyboard")
        XCTAssertNotNil(hittable(last, timeout: 5), "the last reply is not above the keyboard")
        field.typeText("@")
        sleep(2)
        shot("17c-thread-at")
        XCTAssertNotNil(hittable(any("So about"), timeout: 3), "typing @ left the thread blank")
        field.typeText("an")
        sleep(2)
        shot("17d-thread-at-name")
        XCTAssertNotNil(hittable(any("So about"), timeout: 3), "the thread is blank while a name is typed")
    }

    /// CH-96: a steward's "Unverified senders": swipe right = Not spam (the row leaves the list);
    /// an opened one has Not spam and Delete, no reply.
    func testUnverifiedSwipe() {
        let app = launch("unverified")
        let rows = app.buttons.matching(identifier: "unverified-open")
        XCTAssertNotNil(hittable(rows, timeout: 10), "no unverified e-mails listed")
        let before = rows.count
        XCTAssertEqual(before, 2, "the demo has two unverified e-mails")
        shot("120f-unverified-list-test")
        rows.element(boundBy: 0).swipeRight()
        sleep(1)
        let notSpam = app.buttons.matching(identifier: "unverified-swipe-notspam").firstMatch
        if notSpam.exists && notSpam.isHittable { notSpam.tap() }
        let end = Date().addingTimeInterval(5)
        while rows.count >= before && Date() < end { usleep(300_000) }
        XCTAssertEqual(rows.count, before - 1, "Not spam left the row in the list")
        rows.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["unverified-notspam"].waitForExistence(timeout: 5), "no Not spam on the opened e-mail")
        XCTAssertTrue(app.buttons["unverified-delete"].exists, "no Delete on the opened e-mail")
        XCTAssertFalse(app.descendants(matching: .any)["composer-field"].exists, "an unverified e-mail has no reply box")
        shot("120g-unverified-thread-test")
    }

    /// UI-78: no Accept / Decline in the list; a swipe right accepts with Undo 8 s (the row leaves
    /// at once, Undo puts it back); a tap opens the request, where Accept / Decline are.
    func testRequestSwipe() {
        let app = launch("requests")
        // Members: one line with the count; it opens the pending requests (Xavier, 2026-12-09)
        let line = app.buttons["requests-pending"]
        XCTAssertTrue(line.waitForExistence(timeout: 10), "no pending requests line on Members")
        XCTAssertFalse(app.descendants(matching: .any)["request-row"].exists, "the request rows are still on Members")
        line.tap()
        let rows = app.descendants(matching: .any).matching(identifier: "request-row")
        XCTAssertNotNil(hittable(rows, timeout: 10), "no request rows on Members")
        XCTAssertFalse(app.buttons["Accept"].exists, "Accept is still a button in the list")
        let before = rows.count
        rows.element(boundBy: 0).swipeRight()
        sleep(1)
        let accept = app.buttons.matching(identifier: "request-swipe-accept").firstMatch
        if accept.exists && accept.isHittable { accept.tap() }
        shot("55l-request-after-swipe-test")
        let undo = app.descendants(matching: .any).matching(identifier: "request-undo").firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "no Undo after the swipe")
        XCTAssertEqual(rows.count, before - 1, "the accepted request is still in the list")
        shot("55g-request-undo-test")
        undo.tap()
        let end = Date().addingTimeInterval(5)
        while rows.count < before && Date() < end { usleep(300_000) }
        XCTAssertEqual(rows.count, before, "Undo did not put the request back")
        rows.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["request-accept"].waitForExistence(timeout: 5), "the opened request has no Accept")
        XCTAssertTrue(app.buttons["request-decline"].exists, "the opened request has no Decline")
        shot("55h-request-open-test")
    }

    /// Two-part stewards (SPEC 19.74): a belfry steward outside the closed Seed swap gets only the
    /// safety rows in its pull-down, Ask to join at the bottom, and the delete question with the note.
    func testStewardOutside() {
        let app = launch("stewardoutside")
        XCTAssertTrue(app.staticTexts["Remove someone"].waitForExistence(timeout: 10), "no Remove someone in the pull-down")
        XCTAssertTrue(app.staticTexts["Archive this group"].exists, "no Archive this group")
        XCTAssertTrue(app.staticTexts["Delete this group"].exists, "no Delete this group")
        XCTAssertFalse(app.descendants(matching: .any)["pd-settings"].exists, "Settings is offered to a steward outside")
        // the bar's "join-bar" identifier covers the button's own, so it is found by its label
        XCTAssertTrue(app.buttons["Ask to join"].exists || app.buttons["Ask to follow"].exists, "no Ask to join")
        shot("210e-steward-outside-test")
        app.terminate()
        let hold = launch("stewardhold")
        let delete = hold.buttons["steward-delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 10), "no Delete in Emma's message actions")
        delete.tap()
        let note = hold.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "is not told")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5), "the delete question has no steward note")
        shot("210f-steward-delete-test")
    }

    /// A message link in a thread reply opens the message in its channel (it "didn't do anything",
    /// Xavier 2026-12-09: the thread stayed on top), and its box shows the words without marks.
    func testRefInThread() {
        for (screen, name) in [("reflink", "200a"), ("reflinkhome", "200c")] {
            let app = launch(screen)
            XCTAssertTrue(app.staticTexts["Who waters the garden this week?"].waitForExistence(timeout: 12), "\(screen): the thread did not open")
            sleep(1)
            shot("\(name)-reflink-thread")
            let boxes = app.buttons.matching(identifier: "ref-box")
            let box = (0..<boxes.count).map { boxes.element(boundBy: $0) }.last { $0.isHittable }
            XCTAssertNotNil(box, "\(screen): no box in the thread")
            XCTAssertFalse(box?.label.contains("**") ?? false, "the box shows the markdown's marks: \(box?.label ?? "")")
            box?.tap()
            let garden = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "The basil did not survive")).firstMatch
            XCTAssertTrue(garden.waitForExistence(timeout: 8), "\(screen): the tap did not open #Garden")
            shot("\(name)-reflink-opened")
            app.terminate()
        }
    }

    /// MSG-23: a long press on a reaction chip opens its own menu (who reacted, All reactions), never
    /// the message's; All reactions opens the sheet.
    func testReactorsLongPress() {
        let app = launch("feed", ["-pullprobe"])
        let chip = app.buttons["reaction-chip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "no reaction chip in the feed")
        chip.press(forDuration: 1.0)
        let all = app.buttons["All reactions"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5), "the long press opened no menu of who reacted")
        XCTAssertFalse(app.buttons["More reactions"].exists, "the message’s menu opened instead")
        all.tap()
        XCTAssertTrue(app.descendants(matching: .any)["reactors-sheet"].firstMatch.waitForExistence(timeout: 5), "All reactions opened no sheet")
        XCTAssertTrue(app.descendants(matching: .any)["pull-none"].firstMatch.exists, "the sheet took the feed's pull to refresh along")
        sleep(1)
        shot("135c-reactors-longpress")
    }

    /// A screen pushed on a place shows only ‹, never ☰ too (Xavier, 2026-11-22): Messages from Home.
    func testPushedHasNoDrawer() {
        let app = launch("homemessages")
        XCTAssertTrue(app.buttons["New message"].firstMatch.waitForExistence(timeout: 10), "Messages was not pushed on Home")
        sleep(1)
        XCTAssertFalse(app.buttons["all-channels"].exists, "Messages pushed on Home still shows ☰")
        XCTAssertTrue(app.navigationBars.buttons.element(boundBy: 0).exists, "Messages pushed on Home has no ‹")
        shot("57-home-messages-pushed")
    }

    /// A conversation's bar opens its menu, in the order of docs/panes.md; To-dos and who can read
    /// it push their screens, and back shows the menu again.
    func testConversationMenu() {
        let app = launch("dmtodos")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("dm-header").waitForExistence(timeout: 25), "the conversation did not open")
        sleep(1)
        any("dm-header").tap()
        XCTAssertTrue(any("cm-todos").waitForExistence(timeout: 6), "the menu has no To-dos")
        XCTAssertTrue(any("cm-profile").exists, "the menu has no profile")
        XCTAssertLessThan(any("cm-todos").frame.minY, any("cm-profile").frame.minY, "the profile is not last")
        sleep(1)
        shot("60a-conv-menu")
        any("cm-todos").tap()
        XCTAssertTrue(app.navigationBars["To-dos"].waitForExistence(timeout: 6), "To-dos did not open")
        sleep(1)
        shot("60b-conv-todos")
        app.navigationBars.buttons.firstMatch.tap()
        // the row says it can't be hit after the way back, and yet its tap opens the profile (run
        // 51735093070): judged by the picture and by what the tap opens
        XCTAssertTrue(any("cm-profile").waitForExistence(timeout: 6), "back did not show the menu again")
        sleep(2)
        shot("60b2-conv-menu-again")
        any("cm-profile").tap()
        sleep(2)
        XCTAssertTrue(app.staticTexts["lina@demo.belfry.sh"].firstMatch.waitForExistence(timeout: 6), "the menu's row did not open the profile after the way back")
        shot("60c-conv-profile")
    }

    /// A channel's menu: the same rows in the same order as on the web; Search and Notifications
    /// are screens, not sheets.
    func testChannelMenuOrder() {
        let app = launch("details")
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        XCTAssertTrue(any("pd-search").waitForExistence(timeout: 20), "the menu has no Search")
        sleep(1)
        shot("60d-channel-menu")
        var last: CGFloat = -1
        for id in ["pd-who", "pd-search", "pd-todos", "pd-notifications", "pd-members", "pd-invite", "pd-log", "pd-settings"] {
            let e = any(id)
            XCTAssertTrue(e.exists, "the menu has no \(id)")
            XCTAssertGreaterThan(e.frame.minY, last, "\(id) is out of order")
            last = e.frame.minY
        }
        // UI-116: neither has a button in the bar any more
        XCTAssertFalse(app.navigationBars.buttons["Search"].exists, "the bar still has Search")
        XCTAssertFalse(any("channel-bell").exists, "the bar still has the bell")
        any("pd-search").tap()
        XCTAssertTrue(any("channel-search").waitForExistence(timeout: 6), "Search did not open")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(any("pd-who").waitForExistence(timeout: 6), "back did not show the menu again")
        any("pd-who").tap()
        XCTAssertTrue(app.navigationBars["Who can read this"].waitForExistence(timeout: 6), "who can read it did not open")
        shot("60e-channel-who")
    }

    /// New group says who can read it, and the line changes with the choice.
    func testNewGroupSaysWhoReads() {
        let app = launch("groupnew")
        let line = app.descendants(matching: .any)["group-who-reads"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 25), "New group does not say who can read it")
        app.descendants(matching: .any)["group-access-closed"].firstMatch.tap()
        XCTAssertTrue(line.label.contains("Every member of"), "a closed group: \(line.label)")
        app.descendants(matching: .any)["group-access-private"].firstMatch.tap()
        XCTAssertTrue(line.label.contains("Only the people in it"), "a private group: \(line.label)")
        shot("59c-new-group-private")
    }

    /// A conversation with an agent the belfry runs is not end to end: the single lock, and the
    /// sheet says who reads it (docs/belfry-agents.md §13).
    func testAnAgentTheBelfryRunsIsNotEndToEnd() {
        let app = launch("agentlock")
        let lock = app.descendants(matching: .any)["belfry-lock"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 25), "no single lock by the agent's name")
        XCTAssertFalse(app.descendants(matching: .any)["sealed-lock"].firstMatch.exists, "the end-to-end lock shows for an agent the belfry runs")
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "ot end-to-end encrypted")).firstMatch
        if !line.waitForExistence(timeout: 6) { lock.tap() }
        XCTAssertTrue(line.waitForExistence(timeout: 6), "the sheet does not say it")
        sleep(1)
        shot("59b-agent-lock")
    }

    /// One shape (boards one-shape/dm-actions, dm-thread): holding a direct message gives Reply ·
    /// Copy text (no to-do, no Pin in a DM this build); Reply opens the message's thread.
    func testDmMenu() {
        let app = launch("conversation")
        // the conversation itself, not its row in the list (whose line holds the same words: a
        // press on the row only opened the conversation)
        XCTAssertTrue(app.descendants(matching: .any)["dm-header"].firstMatch.waitForExistence(timeout: 20), "the conversation did not open")
        sleep(1)
        let msgs = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "new phone"))
        XCTAssertTrue(msgs.firstMatch.waitForExistence(timeout: 20), "the conversation has no such message")
        let msg = hittable(msgs, timeout: 20)
        XCTAssertNotNil(msg, "the message is not on screen")
        guard let msg else { return }
        waitStill(msg)
        msg.press(forDuration: 1.5)
        // no menu at all is not "a menu without Reply": say which it is
        let menuOpened = app.buttons["Copy text"].waitForExistence(timeout: 6)
        XCTAssertTrue(menuOpened, "holding the message opened no menu")
        XCTAssertTrue(app.buttons["Reply"].exists, "the message's menu has no Reply")
        XCTAssertFalse(app.buttons["Make a to-do"].exists, "a DM's menu offers a to-do")
        XCTAssertFalse(app.buttons["Pin"].exists, "a DM's menu offers Pin")
        sleep(1)
        shot("58-dm-menu")
        app.buttons["Reply"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["dm-thread-field"].firstMatch.waitForExistence(timeout: 8), "Reply did not open the thread")
        sleep(1)
        shot("59-dm-thread-new")
    }

    /// Settings → Channels: the empty Tool library offers Delete, confirmed in the app; it leaves
    /// the list. The Shared kitchen (messages) offers Archive (SPEC 19.35).
    func testDeleteEmptyChannel() {
        let app = launch("settingschannels")
        let kitchen = app.buttons["channels-row-kitchen-7d10"].firstMatch
        XCTAssertTrue(kitchen.waitForExistence(timeout: 10), "no Shared kitchen row in Settings → Channels")
        kitchen.tap()
        let end = app.buttons["channel-end"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 5), "no end row for the kitchen")
        // the row says "Delete or archive…" until the check answers; a slow simulator (dark run of
        // 44317206359) showed "Archive the channel" on screen while a 10 s predicate on the resolved
        // element never saw it: ask the tree afresh for the row with those words, for up to 30 s
        XCTAssertTrue(endRow(app, "Archive the channel").waitForExistence(timeout: 30), "the kitchen's row does not offer Archive")
        shot("57-channel-archive-row")
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)
        // the Tool library is at the end of Community life, below the fold of a lazy list
        let tools = app.buttons["channels-row-tools-2b8e"].firstMatch
        for _ in 0..<4 where !tools.isHittable { app.swipeUp(); sleep(1) }
        XCTAssertTrue(tools.waitForExistence(timeout: 5), "no Tool library row")
        tools.tap()
        XCTAssertTrue(end.waitForExistence(timeout: 10))
        XCTAssertTrue(endRow(app, "Delete the channel").waitForExistence(timeout: 30), "the Tool library's row does not offer Delete")
        end.tap()
        let confirm = app.buttons["channel-end-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no confirmation")
        shot("57-channel-delete-confirm")
        confirm.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: tools)
        waitForExpectations(timeout: 30)
    }

    /// The channel-end row of Settings → Channels whose label holds TEXT (a fresh query each time).
    private func endRow(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.buttons.matching(identifier: "channel-end").matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
    /// Xavier, 22 Dec (CH-115, CH-118, CH-112): a to-do given to everybody shows at once, with the
    /// belfry not answering (`-holdsends`): the row's words, the count under my face, and Everybody
    /// among the swipe's recent choices for the next one.
    /// My to-dos: an open row swiped to the right rests on the column's choices (Other… and the
    /// people it was given to lately); Other… opens the assign sheet; the list still scrolls.
    func testMyTodosSwipe() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-screen", "mytodosopen"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'todo-open' AND label CONTAINS %@", "Sweep the hall")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 40), "no open to-do on My to-dos")
        shot("63a-mytodos-before-swipe")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        var other = app.buttons["todo-swipe-other"].firstMatch
        if !other.waitForExistence(timeout: 6) { other = app.buttons.matching(NSPredicate(format: "label == %@", "Other…")).firstMatch }
        XCTAssertTrue(other.exists, "the swipe did not rest open on its choices")
        sleep(1)
        shot("63b-mytodos-swiped")
        other.tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        shot("63c-mytodos-assign-sheet")
    }

    /// UI-130: Today has three to-dos and Show more; the list has Yours and Open; Claim puts an open
    /// one on me, and it is the first of Yours. The end of every list can be scrolled above the bar.
    func testTodosYoursAndOpen() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-screen", "home"]
        app.launch()
        let more = app.buttons["home-todos"].firstMatch
        for _ in 0..<4 where !(more.waitForExistence(timeout: 8) && more.isHittable) { app.swipeUp() }
        XCTAssertTrue(more.isHittable, "no Show more under the to-dos")
        XCTAssertLessThanOrEqual(app.buttons.matching(identifier: "todo-open").count, 3, "more than three to-dos on Today")
        shot("72a-today-three")
        more.tap()
        let view = app.buttons["mytodos-view-open"].firstMatch
        for _ in 0..<6 where !(view.waitForExistence(timeout: 3) && view.isHittable) { app.swipeUp() }
        shot("72b-todos-yours")
        view.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'todo-open' AND label CONTAINS %@", "Sweep the hall")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), "the open to-do is not under Open")
        shot("72c-todos-open")
        let claim = app.buttons.matching(NSPredicate(format: "identifier == 'todo-claim' AND label CONTAINS %@", "Sweep the hall")).firstMatch
        XCTAssertTrue(claim.isHittable, "no Claim on the open to-do")
        claim.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: row)
        wait(for: [gone], timeout: 8)
        app.segmentedControls.buttons["Yours"].firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8), "claimed, and not under Yours")
        let first = app.buttons.matching(identifier: "todo-open").firstMatch
        XCTAssertTrue(first.label.contains("Sweep the hall"), "what came last is not first: \(first.label)")
        shot("72d-todos-claimed")
        app.navigationBars.buttons.firstMatch.tap()
        // the last row of the long lists, above the bar
        for (tab, last) in [("Today", "home-mentions"), ("Groups", ""), ("Messages", "")] {
            app.tabBars.buttons[tab].firstMatch.tap()
            for _ in 0..<8 { app.swipeUp() }
            sleep(1)
            let bar = app.tabBars.firstMatch.frame.minY
            let cells = app.cells.allElementsBoundByIndex.filter { $0.frame.height > 0 }
            let end = last.isEmpty ? cells.map(\.frame.maxY).max() ?? 0 : app.buttons[last].firstMatch.frame.maxY
            XCTAssertGreaterThan(end, 0, "\(tab): nothing measured")
            XCTAssertLessThanOrEqual(end, bar + 1, "\(tab): the last row stays under the bar")
            shot("72e-end-\(tab)")
        }
    }

    func testTodoEverybodyAtOnce() {
        let app = XCUIApplication()
        // the belfry answers nothing for 150 s from the first thing sent, then accepts everything
        app.launchArguments = ["-demo", "-screen", "todos", "-holdsends", "150"]
        app.launch()
        func rowNamed(_ words: String...) -> XCUIElement {
            var q: XCUIElementQuery = app.buttons
            for w in words { q = q.matching(NSPredicate(format: "label CONTAINS %@", w)) }
            return q.firstMatch
        }
        func face(_ name: String) -> XCUIElement {
            app.buttons.matching(identifier: "dm-todo-face").matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        }
        /// "You: 0 of 2 done today" → (0, 2)
        func count(_ name: String) -> (done: Int, all: Int) {
            let parts = face(name).label.components(separatedBy: " ")
            guard let i = parts.firstIndex(of: "of"), i >= 1, i + 1 < parts.count else { return (-1, -1) }
            return (Int(parts[i - 1]) ?? -1, Int(parts[i + 1]) ?? -1)
        }
        func swipeOpen(_ row: XCUIElement) {
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        func everybodyInList() -> XCUIElement {
            app.buttons.matching(identifier: "assign-special").matching(NSPredicate(format: "label CONTAINS %@", "Everybody")).firstMatch
        }
        let first = "Comment on the 2027 budget", second = "Read the roof quote", third = "Sweep the hall"
        let titles = [first, second, third]
        XCTAssertTrue(rowNamed(first).waitForExistence(timeout: 40), "no to-do row under Nobody in the To-dos column")
        for t in titles { XCTAssertTrue(rowNamed(t).exists, "\(t) is not under Nobody") }
        let before = count("You").all
        XCTAssertGreaterThanOrEqual(before, 1, "everybody's to-dos are not counted under my face: \(face("You").label)")
        // three in a row, as Xavier did (22 Dec). The first as he most likely did it: opened from the
        // list, given from its ⋯, then back
        rowNamed(first).tap()
        let more = app.buttons["todo-more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 20), "the to-do's screen did not open")
        more.tap()
        let give = app.buttons["Give to someone…"].firstMatch
        XCTAssertTrue(give.waitForExistence(timeout: 5), "⋯ does not offer Give to someone…")
        give.tap()
        XCTAssertTrue(everybodyInList().waitForExistence(timeout: 5), "the list has no Everybody")
        everybodyInList().tap()
        sleep(1)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Everybody")).firstMatch.waitForExistence(timeout: 5), "the open to-do's bar does not say Everybody at once")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(rowNamed(first, "Everybody").waitForExistence(timeout: 5), "the row does not say Everybody at once")
        XCTAssertEqual(count("You").all, before + 1, "the count under my face did not go up at once: \(face("You").label)")
        sleep(1)
        shot("60a-todo-everybody-given")
        // the second: swiped open, Other…, Everybody in the list
        swipeOpen(rowNamed(second))
        /// A choice the open swipe offers: by its identifier, else by its words.
        func swipeChoice(_ id: String, _ words: String) -> XCUIElement {
            let byId = app.buttons[id].firstMatch
            if byId.waitForExistence(timeout: 6) { return byId }
            let byWords = app.buttons.matching(NSPredicate(format: "label == %@", words)).firstMatch
            if !byWords.exists { print("TODOEVERYBODY-TREE-BEGIN\n" + app.debugDescription + "\nTODOEVERYBODY-TREE-END") }
            return byWords
        }
        let other = swipeChoice("todo-swipe-other", "Other…")
        XCTAssertTrue(other.exists, "the swipe did not rest open on its choices")
        XCTAssertTrue(swipeChoice("todo-swipe-everybody", "Give to everybody").exists, "Everybody is not among the swipe's recent choices")
        sleep(1)
        shot("60b-todo-swipe-everybody")
        other.tap()
        XCTAssertTrue(everybodyInList().waitForExistence(timeout: 5), "the list has no Everybody")
        everybodyInList().tap()
        XCTAssertTrue(rowNamed(second, "Everybody").waitForExistence(timeout: 5), "the second row does not say Everybody at once")
        // the third: the swipe's own Everybody cell
        swipeOpen(rowNamed(third))
        let choice = swipeChoice("todo-swipe-everybody", "Give to everybody")
        XCTAssertTrue(choice.exists, "Everybody is not among the third row's choices")
        choice.tap()
        XCTAssertTrue(rowNamed(third, "Everybody").waitForExistence(timeout: 5), "the third row does not say Everybody at once")
        XCTAssertEqual(count("You").all, before + 3, "the count under my face did not go up for all three: \(face("You").label)")
        func allThreeSayEverybody(_ whenWords: String) {
            for t in titles {
                XCTAssertTrue(rowNamed(t, "Everybody").waitForExistence(timeout: 5), "\(whenWords): the row of \(t) does not say Everybody")
                XCTAssertFalse(rowNamed(t, "Nobody yet").exists, "\(whenWords): the row of \(t) still says Nobody yet (the row Xavier saw)")
            }
        }
        // my face: all three are there and say Everybody
        face("You").tap()
        allThreeSayEverybody("under my face, not sent yet")
        sleep(1)
        shot("60c-todo-everybody-mine")
        // … and once more after the belfry has accepted them (the local items replaced)
        let sending = app.descendants(matching: .any).matching(identifier: "todo-row-who-sending").firstMatch
        let end = Date().addingTimeInterval(240)
        while sending.exists && Date() < end { sleep(3) }
        XCTAssertFalse(sending.exists, "the demo never accepted what was sent")
        sleep(2)
        allThreeSayEverybody("under my face, accepted")
        XCTAssertEqual(count("You").all, before + 3, "accepted: the count under my face changed: \(face("You").label)")
        shot("60d-todo-everybody-accepted")
        face("You").tap() // no face
        allThreeSayEverybody("no face picked, accepted")
        // Xavier, 22 Dec: "It should just be shown as done on my list, but it should still be on
        // Lane's list": I tick an everybody's to-do, then pick another face
        let theirs = count("Ben")
        XCTAssertGreaterThanOrEqual(theirs.all, 4, "everybody's to-dos are not counted under Ben's face: \(face("Ben").label)")
        rowNamed(third).tap()
        let tick = app.buttons["todo-tick"].firstMatch
        XCTAssertTrue(tick.waitForExistence(timeout: 20), "the to-do's screen did not open")
        tick.tap()
        sleep(1)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(rowNamed(third, "you did it").waitForExistence(timeout: 8), "with no face picked my own done does not show: \(rowNamed(third).label)")
        face("Ben").tap()
        XCTAssertTrue(rowNamed(third, "Everybody").waitForExistence(timeout: 5), "my done took it off Ben's list")
        XCTAssertFalse(rowNamed(third, "did it").exists, "under Ben's face it shows as done: \(rowNamed(third).label)")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Done today")).firstMatch.exists, "Ben's list has a Done today section after MY tick")
        let after = count("Ben")
        XCTAssertEqual(after.all, theirs.all, "my done changed how many Ben has: \(face("Ben").label)")
        XCTAssertEqual(after.done, theirs.done, "my done counts as Ben's: \(face("Ben").label)")
        sleep(1)
        shot("60e-todo-everybody-my-done-his-face")
    }

    /// CH-125: an open to-do is one list; "Show more" under its text opens in place (the rows Edit
    /// and the due date) and is no row of ⋯; who and where are the bar's second line.
    /// MSG-113: a channel's feed shows no action buttons; a tap on a message opens it, and the
    /// buttons are there under the message.
    func testMessageOpensOnTap() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-screen", "reqclose"]
        app.launch()
        let row = app.descendants(matching: .any).matching(identifier: "message-row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 40), "no message in #requests")
        sleep(2)
        let actions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'button-'"))
        XCTAssertEqual(actions.count, 0, "an action button shows in the feed")
        shot("65a-feed-no-buttons")
        // each message opens on a tap; the one whose request is still open has its button there
        let rows = app.descendants(matching: .any).matching(identifier: "message-row")
        let n = min(rows.count, 4)
        var opened = 0, withButton = false
        for i in 0..<n {
            rows.element(boundBy: i).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            let replies = app.staticTexts.matching(NSPredicate(format: "label == 'No replies yet' OR label ENDSWITH 'reply' OR label ENDSWITH 'replies'")).firstMatch
            guard replies.waitForExistence(timeout: 8) else { continue }
            opened += 1
            sleep(1)
            if actions.count > 0 { withButton = true; shot("65b-message-opened"); break }
            if i == 0 { shot("65c-message-opened-no-button") }
            app.navigationBars.buttons.firstMatch.exists ? app.navigationBars.buttons.firstMatch.tap() : app.buttons["Back"].firstMatch.tap()
            sleep(1)
        }
        XCTAssertGreaterThan(opened, 0, "a tap on a message did not open it")
        if !withButton { print("MSG113-TREE-BEGIN\n" + app.debugDescription + "\nMSG113-TREE-END") }
        XCTAssertTrue(withButton, "no opened message had its action button")
    }

    /// "Add a picture or a file" behind Show more on a channel's to-do: its menu offers Photos and
    /// File (and Take a picture where there is a camera: never in the simulator).
    func testTodoAddFile() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-screen", "todo"]
        app.launch()
        let more = app.buttons["todo-show-more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 40), "no Show more under the to-do")
        more.tap()
        let add = app.descendants(matching: .any)["todo-add-file"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "no Add a picture or a file behind Show more")
        shot("64a-todo-add-file-row")
        add.tap()
        XCTAssertTrue(app.buttons["Photos"].firstMatch.waitForExistence(timeout: 5), "the menu has no Photos")
        XCTAssertTrue(app.buttons["File"].firstMatch.exists, "the menu has no File")
        sleep(1)
        shot("64b-todo-add-file-menu")
    }

    /// CH-130: an open to-do that is on me: Start, then Pause and Done, as buttons; the bar says
    /// who · due · where; Everybody's has one Done and no Start.
    func testTodoMineButtons() {
        func open(_ pick: String) -> XCUIApplication {
            let app = XCUIApplication()
            app.launchArguments = ["-demo", "-screen", "todo", "-todo", pick]
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["todo-full-title"].firstMatch.waitForExistence(timeout: 25), "the to-do (\(pick)) did not open")
            sleep(2)
            return app
        }
        var app = open("mine")
        let start = app.buttons["todo-start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5), "no Start on an open to-do that is on me")
        XCTAssertFalse(app.buttons["todo-done"].firstMatch.exists, "Done shows before Start")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "You")).firstMatch.exists, "the bar does not say it is on me")
        shot("69a-todo-start")
        start.tap()
        XCTAssertTrue(app.buttons["todo-pause"].firstMatch.waitForExistence(timeout: 8), "no Pause after Start")
        XCTAssertTrue(app.buttons["todo-done"].firstMatch.exists, "no Done after Start")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "started it")).firstMatch.waitForExistence(timeout: 5), "the feed has no line for the start")
        sleep(1)
        shot("69b-todo-pause-done")
        app.buttons["todo-pause"].firstMatch.tap()
        XCTAssertTrue(app.buttons["todo-start"].firstMatch.waitForExistence(timeout: 8), "no Start after Pause")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "stopped working on it")).firstMatch.waitForExistence(timeout: 5), "the feed has no line for the stop")
        app.terminate()
        // everybody's, mine not done yet: one Done, no Start
        app = open("allopen")
        XCTAssertTrue(app.buttons["todo-done"].firstMatch.waitForExistence(timeout: 5), "no Done on everybody's to-do")
        XCTAssertFalse(app.buttons["todo-start"].firstMatch.exists, "Start on everybody's to-do")
        shot("69c-todo-everybody")
        app.buttons["todo-done"].firstMatch.tap()
        sleep(2)
        XCTAssertFalse(app.buttons["todo-done"].firstMatch.exists, "Done is still there after I did mine")
        shot("69d-todo-everybody-done")
    }

    /// CH-109: "Move to…" in a to-do's ⋯: the list of places, a tap moves it; the old place says
    /// where it went and offers Open; the new one says where it came from.
    func testTodoMove() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-screen", "todo", "-todo", "mine"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["todo-full-title"].firstMatch.waitForExistence(timeout: 25), "the to-do did not open")
        sleep(2)
        app.buttons["todo-more"].firstMatch.tap()
        let item = app.buttons["Move to…"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "⋯ has no Move to…")
        item.tap()
        XCTAssertTrue(app.descendants(matching: .any)["move-now"].firstMatch.waitForExistence(timeout: 8), "Move to does not say where it is now")
        let to = app.buttons.matching(identifier: "move-to").firstMatch
        XCTAssertTrue(to.waitForExistence(timeout: 5), "Move to lists no other place")
        sleep(1)
        shot("70a-move-to")
        to.tap()
        let moved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Moved to")).firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 15), "the old place does not say where it went")
        XCTAssertTrue(app.descendants(matching: .any)["todo-moved-foot"].firstMatch.exists, "the moved to-do still has a comment field")
        XCTAssertFalse(app.buttons["todo-start"].firstMatch.exists, "the moved to-do still offers Start")
        sleep(1)
        shot("70b-moved-old")
        let open = app.buttons["todo-moved-open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5), "no Open on the moved to-do")
        open.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "moved this here from")).firstMatch.waitForExistence(timeout: 10), "the new place does not say where it came from")
        XCTAssertTrue(app.buttons["todo-start"].firstMatch.waitForExistence(timeout: 5), "it did not arrive on me")
        sleep(1)
        shot("70c-moved-new")
    }

    func testTodoOneList() {
        func open(_ pick: String?) -> XCUIApplication {
            let app = XCUIApplication()
            app.launchArguments = ["-demo", "-screen", "todo"] + (pick.map { ["-todo", $0] } ?? [])
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["todo-full-title"].firstMatch.waitForExistence(timeout: 25), "the to-do (\(pick ?? "short")) did not open")
            sleep(2)
            return app
        }
        // the short one: folded, then open
        var app = open(nil)
        let more = app.buttons["todo-show-more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "no Show more under the to-do")
        XCTAssertEqual(more.label, "Show more")
        // (the bar's own identifier covers its lines: found by their words)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "in Town square")).firstMatch.exists, "the bar does not say where the to-do is")
        // CH-130: the due date is in the bar ("who · due · where"), no line under the title
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", " · due ")).firstMatch.exists, "the bar does not say when the to-do is due")
        XCTAssertFalse(app.descendants(matching: .any)["todo-due"].firstMatch.exists, "a due line is still under the title")
        XCTAssertFalse(app.descendants(matching: .any)["todo-edit"].firstMatch.exists, "Edit shows before Show more")
        shot("59a-todo-short")
        more.tap()
        XCTAssertTrue(app.descendants(matching: .any)["todo-edit"].firstMatch.waitForExistence(timeout: 5), "Show more shows no Edit row")
        XCTAssertTrue(app.descendants(matching: .any)["todo-due-row"].firstMatch.exists, "Show more shows no due date row")
        XCTAssertEqual(app.buttons["todo-show-more"].firstMatch.label, "Show less")
        sleep(1)
        shot("59b-todo-short-open")
        // ⋯ has no Show details / Show less
        app.buttons["todo-more"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Copy link"].firstMatch.waitForExistence(timeout: 5), "the ⋯ menu did not open")
        XCTAssertFalse(app.buttons["Show details"].exists, "Show details is still in ⋯")
        sleep(1)
        shot("59c-todo-menu")
        app.terminate()
        // a long text with a picture and a PDF, on someone: folded, then open
        app = open("text")
        XCTAssertTrue(app.descendants(matching: .any)["todo-files"].firstMatch.exists, "the to-do's files do not show while folded")
        shot("59d-todo-long")
        app.buttons["todo-show-more"].firstMatch.tap()
        sleep(1)
        shot("59e-todo-long-open")
        // nothing is cut once open: the list's lines wrap; further down the rows and Show less
        app.swipeUp()
        sleep(1)
        XCTAssertTrue(app.buttons["todo-show-more"].firstMatch.exists, "no Show less under an open long to-do")
        shot("59e2-todo-long-open-end")
        app.terminate()
        // a file, on nobody
        app = open("files")
        shot("59f-todo-files-nobody")
        app.terminate()
        // everybody's
        app = open("everybody")
        shot("59g-todo-everybody")
        app.terminate()
        // everybody's that nobody did yet
        app = open("allopen")
        // an open channel, nobody did it yet: who · where, no count (CH-130)
        // (the bar's own identifier covers its texts: they are found by their words)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "Everybody")).firstMatch.waitForExistence(timeout: 6), "the bar of an everybody's to-do does not start with Everybody")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (label CONTAINS %@)", "· in ", "done")).firstMatch.exists, "the bar of an everybody's to-do nobody did is not who · where")
        shot("59g2-todo-everybody-open")
        app.terminate()
        // done
        app = open("done")
        XCTAssertTrue(app.descendants(matching: .any)["todo-done-day"].firstMatch.waitForExistence(timeout: 5), "a done to-do has no Done line under its title")
        shot("59h-todo-done")
    }

    /// CH-106: a to-do that is not mine can be edited (title, description); the change is a line in
    /// its feed, and a tap on the line shows that version.
    func testTodoEditByAnyone() {
        let app = launch("todo")
        let more = app.buttons["todo-more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 40), "the to-do's screen did not open")
        more.tap()
        let edit = app.buttons["Edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "the ⋯ menu has no Edit")
        edit.tap()
        let title = app.descendants(matching: .any)["todo-edit-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 6), "the edit screen has no Title field")
        sleep(1)
        title.tap()
        title.typeText(" again")
        sleep(1)
        shot("58e-todo-edit")
        app.descendants(matching: .any)["todo-edit-save"].firstMatch.tap()
        let line = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "changed the title")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 8), "the edit is no line in the to-do's feed")
        sleep(1)
        shot("58f-todo-edited-line")
        line.tap()
        XCTAssertTrue(app.descendants(matching: .any)["todo-version-title"].firstMatch.waitForExistence(timeout: 6), "a tap on the edit's line shows no version")
        sleep(1)
        shot("58g-todo-version")
    }

    /// The To-dos column opens on Nobody (CH-110); a row swiped right goes on me (CH-112); the open
    /// to-do's ⋯ offers Assign to me / Give to someone… / Put it back to Nobody (CH-116).
    func testTodoAssign() {
        let app = launch("todos")
        // the To-dos column opens on Nobody (CH-110); its row is found by its title (a container's
        // identifier reaches every button in it)
        func rowNamed(_ words: String...) -> XCUIElement {
            // the rows are lazy since 2026-12-20: there they keep their own identifier
            // by its words alone: in the scroll view the row's button carries no identifier at all
            // (run 50684728822's printed screen), in the List it had the column's
            var q: XCUIElementQuery = app.buttons
            for w in words { q = q.matching(NSPredicate(format: "label CONTAINS %@", w)) }
            return q.firstMatch
        }
        let title = "Comment on the 2027 budget"
        let row = rowNamed(title)
        if !row.waitForExistence(timeout: 12) {
            // what is on screen instead (the log of a failed run is the only eye here)
            print("TODOASSIGN-TREE-BEGIN\n" + app.debugDescription + "\nTODOASSIGN-TREE-END")
        }
        XCTAssertTrue(row.exists, "no to-do row under Nobody in the To-dos column")
        XCTAssertFalse(rowNamed("front door lock").exists, "the column did not open on Nobody")
        // CH-112: swiped right past the first level and let go = Me (a slow drag: the strip follows the finger)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        // it left Nobody; the picked face tapped again shows everything
        let nobody = app.buttons.matching(identifier: "dm-todo-face").matching(NSPredicate(format: "label BEGINSWITH %@", "Nobody yet")).firstMatch
        XCTAssertTrue(nobody.waitForExistence(timeout: 5), "no Nobody face")
        nobody.tap()
        XCTAssertTrue(rowNamed(title, "You").waitForExistence(timeout: 8), "the right swipe did not put it on me")
        sleep(1)
        shot("58a-todo-swiped-me")
        rowNamed(title).tap()
        let more = app.buttons["todo-more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "the to-do's screen did not open")
        // Xavier 2026-11-30: the ⋯ menu has Copy link; a held comment reacts and copies its link
        more.tap()
        XCTAssertTrue(app.buttons["Copy link"].firstMatch.waitForExistence(timeout: 5), "the ⋯ menu has no Copy link")
        sleep(1)
        shot("58c-todo-more-link")
        app.buttons["Copy link"].firstMatch.tap()
        let field = app.descendants(matching: .any)["todo-comment"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no Comment field")
        sleep(1) // the menu finishes closing first
        field.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the Comment field took no focus")
        field.typeText("Held comment")
        app.buttons["Send"].firstMatch.tap()
        let said = app.staticTexts["Held comment"].firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 8), "the comment did not show")
        sleep(2) // the outbox sends it (demo): a pending comment has no reactions
        said.press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Copy link"].firstMatch.waitForExistence(timeout: 5), "a held comment has no Copy link")
        XCTAssertTrue(app.buttons["More reactions"].firstMatch.exists, "a held comment has no reactions")
        sleep(1)
        shot("58d-todo-comment-held")
        // close the menu: a tap at the top of the screen
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        sleep(1)
        // CH-116: no big buttons, no menu behind the top bar; ⋯ offers who it goes on
        XCTAssertTrue(app.descendants(matching: .any)["todo-header"].firstMatch.waitForExistence(timeout: 5), "no top bar on the to-do")
        XCTAssertFalse(app.buttons["todo-header"].exists, "the top bar is still a button")
        XCTAssertFalse(app.buttons["Reassign…"].exists, "the big buttons are still there")
        let header = more
        header.tap()
        XCTAssertTrue(app.buttons["Put it back to Nobody"].firstMatch.waitForExistence(timeout: 5), "the top bar does not offer Put it back to Nobody")
        XCTAssertTrue(app.buttons["Start working on it"].firstMatch.exists, "the top bar does not offer Start working on it")
        XCTAssertTrue(app.buttons["Mark as done"].firstMatch.exists, "the top bar does not offer Mark as done")
        let give = app.buttons["Give to someone…"].firstMatch
        XCTAssertTrue(give.exists, "the top bar does not offer Give to someone…")
        sleep(1)
        shot("58-todo")
        give.tap()
        let person = app.buttons.matching(identifier: "assign-person").element(boundBy: 1)
        XCTAssertTrue(person.waitForExistence(timeout: 5), "no one to assign")
        shot("58-todo-assign")
        person.tap()
        sleep(2)
        header.tap()
        let mine = app.buttons["Assign to me"].firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 8), "given to someone, the top bar does not offer Assign to me")
        sleep(1)
        shot("58b-todo-assigned")
        mine.tap()
        sleep(1)
        header.tap()
        XCTAssertTrue(app.buttons["Put it back to Nobody"].firstMatch.waitForExistence(timeout: 8), "Assign to me did not put it on me")
        app.buttons["Put it back to Nobody"].firstMatch.tap()
    }

    /// Xavier 2026-12-01: an e-mail thread in the inbox's feed swipes right to Assign to me and
    /// left to Close (Delete waits for the lead's live check: not in this build).
    func testMailSwipe() {
        let app = launch("mailfeed")
        let row = app.buttons["mail-thread-row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), "no e-mail thread in the feed")
        func drag(_ to: CGFloat) {
            let from = row.coordinate(withNormalizedOffset: CGVector(dx: to > 0 ? 0.1 : 0.9, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: (to > 0 ? 0.1 : 0.9) + to, dy: 0.5)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        drag(0.35) // past the first stage (80 pt), short of the second (190 pt)
        XCTAssertTrue(app.staticTexts["You have it"].firstMatch.waitForExistence(timeout: 8), "a right swipe did not assign it to me")
        sleep(1)
        shot("120c-mail-swipe-mine")
        drag(-0.35)
        XCTAssertTrue(app.staticTexts["Closed"].firstMatch.waitForExistence(timeout: 8), "a left swipe did not close it")
        sleep(1)
        shot("120d-mail-swipe-closed")
        // further left (past 190 pt): Delete, with no question (Xavier, 2026-12-08; Sam is a belfry
        // admin; the demo answers 200 without the network)
        let before = app.buttons.matching(identifier: "mail-thread-row").count
        drag(-0.8)
        XCTAssertFalse(app.staticTexts["Delete this e-mail thread for everyone?"].firstMatch.waitForExistence(timeout: 2), "the delete still asks first")
        let deadline = Date().addingTimeInterval(10)
        while app.buttons.matching(identifier: "mail-thread-row").count >= before, Date() < deadline { sleep(1) }
        XCTAssertLessThan(app.buttons.matching(identifier: "mail-thread-row").count, before, "the deleted thread is still in the feed")
    }

    /// Round 7: a member link shows "You're invited…" (no channel); Sign up → name, e-mail, the
    /// code (demo 123456) → a member: no guest Home, no application form.
    func testMemberLinkSignUp() {
        let app = XCUIApplication()
        app.launchArguments = ["-join", "member"]
        app.launch()
        let signup = app.buttons["member-signup"].firstMatch
        XCTAssertTrue(signup.waitForExistence(timeout: 15), "no member invite screen")
        XCTAssertTrue(app.staticTexts["member-invite-title"].exists)
        shot("59-member-invite")
        signup.tap()
        let name = app.textFields["The name people here will see"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 15), "the Join sheet did not open")
        name.tap()
        name.typeText("Lou")
        let email = app.textFields["you@example.org"].firstMatch
        email.tap()
        email.typeText("lou@example.org")
        app.buttons["Continue"].firstMatch.tap()
        let code = app.textFields["6-digit code"].firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 8), "no code step")
        sleep(1)
        code.tap()
        code.typeText("123456")
        let home = app.descendants(matching: .any)["today-belfry"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), "not in the belfry after the code")
        sleep(2)
        XCTAssertFalse(app.buttons["guest-apply"].exists, "a member saw the application form")
        XCTAssertFalse(app.buttons["member-signup"].exists, "still on the invite screen")
        shot("59-member-in")
    }

    // ---- the real app against a belfry inside it (App/Sources/PretendBelfry.swift) ----

    private func pretend(_ mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-pretend", mode]
        app.launch()
        return app
    }

    /// "Your request is pending" goes on by itself once a steward said yes: nothing is touched (SPEC 19.115).
    func testAPendingRequestGoesOnByItself() {
        let app = pretend("pending")
        let title = app.staticTexts["Your request is pending"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), "the waiting request is not shown at the start")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "in the belfry before anybody approved")
        shot("174c-pending-waits")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 40), "approved, and the app did not go on")
        XCTAssertFalse(title.exists, "the pending screen is still there")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "saved")).firstMatch.exists, "something was not saved")
        shot("174d-pending-approved")
    }

    /// The belfry ended the session: the signed-out screen comes by itself, says what waits, offers the
    /// sign-in, and is there again at the next start (SPEC 19.113).
    func testSignedOutScreen() {
        var app = pretend("closed")
        XCTAssertTrue(app.staticTexts["Pretend: ready"].waitForExistence(timeout: 30), "no account was set up")
        app.terminate()
        for start in 1...2 {
            app = pretend("ended")
            let title = app.staticTexts["You were signed out on this phone."].firstMatch
            guard title.waitForExistence(timeout: 30) else {
                shot("151c-not-signed-out-\(start)")
                return XCTFail("start \(start): no signed-out screen")
            }
            let unsent = app.staticTexts["closed-unsent"].firstMatch
            if unsent.waitForExistence(timeout: 5) {
                XCTAssertEqual(unsent.label, "1 message hasn't been sent yet.", "start \(start)")
            } else {
                shot("151c-nothing-unsent-\(start)")
                XCTFail("start \(start): it does not say what waits")
            }
            XCTAssertFalse(app.tabBars.firstMatch.exists, "the account still shows")
            if start == 1 { shot("151c-signed-out-by-belfry"); app.terminate() }
        }
        app.buttons["closed-login"].firstMatch.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "Log in opens no sign-in")
        cancel.tap()
        XCTAssertTrue(app.buttons["closed-login"].firstMatch.waitForExistence(timeout: 10), "Cancel does not lead back")
        app.buttons["closed-clear"].firstMatch.tap()
        XCTAssertTrue(app.alerts["Clear everything here?"].waitForExistence(timeout: 5), "Clear does not ask first")
        app.alerts.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["You were signed out on this phone."].firstMatch.exists)
    }

    /// A guest becomes a member while the app is open: what Lina wrote encrypted opens, and what is
    /// written next leaves encrypted, two copies, none unencrypted (SPEC 19.117). Told by the belfry's 1985 alone.
    /// Not covered here: the account's key is on the phone instead of the belfry's signer, the message is sent
    /// by code and not typed, there is no real socket, and the role noticed at the app's return to the front.
    func testAGuestWhoBecomesAMemberWritesEncrypted() { becomesAMember("role1985") }

    /// The same, told by the 9000 in general alone, and the register still says "guest" for 30 seconds
    /// after it: asked again. The same limits.
    func testAGuestMadeAMemberByTheLineInGeneral() { becomesAMember("role9000") }

    /// A member whose lines read like a guest's starts without a connection: never a guest on screen before
    /// the belfry says so; asked once online; its answer is there at the next start without one (SPEC 19.122).
    func testAMemberOfflineIsNoGuest() {
        let said = pretend("roleoffline").staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Role: ")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 260), "it did not come to an end")
        XCTAssertEqual(said.label, "Role: no guest, kept as member")
    }

    private func becomesAMember(_ mode: String) {
        let app = pretend(mode)
        let said = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Role: ")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 240), "it did not come to an end")
        if said.label != "Role: encrypted 2, unencrypted 0" { shot("174e-\(mode)") }
        XCTAssertEqual(said.label, "Role: encrypted 2, unencrypted 0")
    }
}
