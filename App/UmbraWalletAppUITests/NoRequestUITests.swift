// SC-006 of project 00072 (its iOS plan's tasks 6.10 and 6.11), as a UI test through the stand-in
// (`scripts/stand-in-server.mjs --topics --control`, started by `scripts/ui-test.sh`): with no request of its user and
// nothing found by the scan, a wallet sends no manifest, mask or call, and in step with the topic nothing at all. The
// public test phrase (its scan finds nothing on Preprod's new heights) follows its topics with the stand-in's made-up
// frames off: a minute in step, no request while heights apply; the WebSocket cut for a minute (every socket closed,
// every new one refused): updates of the files alone (the server's height, every file as of it), about every 10
// seconds; the WebSocket back (a missed height): one update, the same, then nothing again. What a wallet's scan finds is
// read after the delay with a sync's requests: `TopicTests` checks that against a stand-in module. The stand-in's log,
// marked at each change (`OUT/stand-in.jsonl`), is the record; what the test counted goes to `CHECKS/sc006.txt`. The
// wallet reads its unshielded tokens from the first sync: while the socket is down and when it is back, it also reads the
// changes of its unshielded address (`/unshielded/changes`), a public read by address, counted apart from the files.

import XCTest

extension UmbraWalletAppUITests {
    func testNoRequestWithoutTheUser() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        // The stand-in serves the whole suite: its made-up frames and the WebSocket back as they were, whatever happens.
        defer {
            control("socket", body: #"{"open":true}"#)
            control("made-up", body: #"{"on":true}"#)
        }
        control("made-up", body: #"{"on":false}"#)
        control("mark", body: "SC-006: the public phrase opened (its sync, the user's request)")
        restore(app, Self.publicPhrase)
        let following = NSPredicate(format: "label ENDSWITH 'following new heights'")
        wait(for: [expectation(for: following, evaluatedWith: app.buttons["sync-status"])], timeout: 90)
        let files = { self.received(match: Self.fileRoutes) }
        let manifests = { self.received(match: Self.manifestRoutes) }
        let unshieldedChanges = { self.received(match: "^/unshielded/changes\\?") }

        // In step: a minute, heights applied from the topic, no request.
        Thread.sleep(forTimeInterval: 3)
        control("mark", body: "SC-006: in step, 60 s")
        let inStep = received("/")
        let heightBefore = statusHeight(app)
        Thread.sleep(forTimeInterval: 60)
        let sentInStep = received("/") - inStep
        let heightAfter = statusHeight(app)
        XCTAssertEqual(sentInStep, 0, "in step: no request")
        XCTAssertGreaterThan(heightAfter, heightBefore, "heights applied from the topic")

        // The WebSocket cut: the files alone, as of the server's height, about every 10 seconds.
        control("mark", body: "SC-006: the WebSocket cut, 60 s")
        let cutAll = received("/"), cutFiles = files(), cutUnshielded = unshieldedChanges()
        control("socket", body: #"{"open":false}"#)
        let notConnected = NSPredicate(format: "label ENDSWITH %@", "reading the files' tails")
        wait(for: [expectation(for: notConnected, evaluatedWith: app.buttons["sync-status"])], timeout: 20)
        Thread.sleep(forTimeInterval: 60)
        let sentCut = received("/") - cutAll, filesCut = files() - cutFiles, unshieldedCut = unshieldedChanges() - cutUnshielded
        XCTAssertGreaterThan(filesCut, 0, "tail reads while the socket is down")
        XCTAssertGreaterThan(unshieldedCut, 0, "the unshielded changes read while the socket is down")
        XCTAssertEqual(sentCut, filesCut + unshieldedCut, "only the files and the unshielded changes: no manifest, mask or call")

        // Back: every file as of the server's height, which puts them in step, then nothing.
        control("mark", body: "SC-006: the WebSocket back")
        let backAll = received("/"), backManifests = manifests(), filesAfterCut = files(), unshieldedAfterCut = unshieldedChanges()
        control("socket", body: #"{"open":true}"#)
        wait(for: [expectation(for: following, evaluatedWith: app.buttons["sync-status"])], timeout: 60)
        Thread.sleep(forTimeInterval: 5)
        let sentBack = received("/") - backAll, manifestsBack = manifests() - backManifests
        let unshieldedBack = unshieldedChanges() - unshieldedAfterCut
        XCTAssertEqual(manifestsBack, 0, "no manifest: the files are in step at the height they were read as of")
        XCTAssertGreaterThan(unshieldedBack, 0, "the unshielded changes read at the reconnect")
        XCTAssertEqual(sentBack, files() - filesAfterCut + unshieldedBack,
                       "back: the files and the unshielded changes alone, no manifest, mask or call")
        control("mark", body: "SC-006: in step again, 30 s")
        let again = received("/")
        Thread.sleep(forTimeInterval: 30)
        let sentAgain = received("/") - again
        XCTAssertEqual(sentAgain, 0, "in step again: no request")

        // No sync ran on its own: the last incremental sync is none; the last update read nothing privately.
        tab(app, "Details")
        let header = syncHeader(app, full: false)
        XCTAssertEqual(header.label, "Last incremental sync", "no sync without a request")
        let check = app.sectionHeader("last-update")
        app.revealSection("last-update")
        XCTAssertFalse(check.label.contains("read privately"), check.label)
        record("sc006.txt", "in step 60 s: \(sentInStep) requests, heights \(heightBefore) → \(heightAfter)\tcut 60 s: \(sentCut) requests, \(filesCut) of "
            + "them files', \(unshieldedCut) unshielded changes\tback: \(sentBack) requests, \(unshieldedBack) unshielded changes, \(manifestsBack) manifests\tin step again 30 s: \(sentAgain)\t\(check.label)")
    }
}
