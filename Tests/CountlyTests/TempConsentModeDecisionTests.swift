//
//  TempConsentModeDecisionTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// What a yes and a no for all features do with what was recorded before.
final class TempConsentModeDecisionTests: TempConsentModeTestCase {

    // MARK: - A yes

    /// A yes sends the whole visit as one session, in the order and with the times of
    /// the recording, and the consent last. The settings request and the health check
    /// go out once, after the decision.
    func testGiveAllSendsTheVisitInOrderWithItsTimes() {
        let countly = start(undecidedConfig())
        let recordedFrom = now(countly) - 60_000
        recordVisit(countly)
        let recordedUntil = now(countly)
        letTimePass()

        let decidedAt = Date()
        countly.consent.giveAllConsents()
        for kind in ["consent", "method=sc", "hc"] { waitForRequest(kind) }
        settle()

        let visit = Array(server.queued.dropLast())
        XCTAssertEqual(visit.map(\.kind), ["begin_session"] + visitKinds)
        let events = visit.flatMap(\.events)
        XCTAssertEqual(events.map { $0["key"] as? String }, ["[CLY]_view", "purchase", "not_sent_yet"])
        // the last event was not in a request yet, so its request is as old as the decision
        let requestTimes = visit.dropLast().map(\.timestamp)
        XCTAssertTrue(requestTimes.allSatisfy((recordedFrom...recordedUntil).contains), "\(requestTimes)")
        XCTAssertEqual(requestTimes, requestTimes.sorted())
        let eventTimes = events.map { TestUtils.int64($0["timestamp"]) ?? 0 }
        XCTAssertTrue(eventTimes.allSatisfy((recordedFrom...recordedUntil).contains), "\(eventTimes)")

        XCTAssertEqual(server.queued.last?.kind, "consent")
        XCTAssertEqual(givenFeatures(server.queued.last), everyFeature)
        XCTAssertEqual(server.received("method=sc").count, 1)
        XCTAssertEqual(server.received("hc").count, 1)
        XCTAssertTrue(server.received.allSatisfy { $0.receivedAt >= decidedAt }, "nothing left before the decision")
        XCTAssertEqual(requestQueue(of: countly), [])
        XCTAssertTrue(core(of: countly).modules.sessions.isSessionStarted, "the session goes on")
    }

    /// A yes stores what was recorded, so that it is sent later when the server can
    /// not be reached.
    func testGiveAllStoresWhatWasRecorded() {
        server.isReachable = false
        let countly = start(undecidedConfig())
        recordVisit(countly)
        countly.consent.giveAllConsents()
        XCTAssertEqual(storedKinds(countly), ["begin_session"] + visitKinds + ["consent"])
    }

    /// The features that need answers of the server ignore calls before the decision
    /// and start with a yes.
    func testGiveAllStartsTheFeaturesThatWaited() {
        let config = undecidedConfig()
        config.enableRemoteConfigAutomaticTriggers = true
        let countly = start(config)
        countly.remoteConfig.downloadKeys()
        countly.remoteConfig.enrollIntoABTests(forKeys: ["key"])
        countly.feedback.getAvailableFeedbackWidgets { _, _ in }
        countly.content.enterContentZone()
        countly.content.previewContent("0123456789abcdef01234567")
        settle()
        XCTAssertEqual(server.received.map(\.path), [])

        countly.consent.giveAllConsents()
        waitForRequest("method=rc")
        settle()
        XCTAssertEqual(server.received("method=rc").count, 1)
        XCTAssertNotNil(server.received("method=rc").first?.parameters["metrics"])
        XCTAssertEqual(server.received.filter { $0.path.contains("content") }.map(\.path), [])

        countly.feedback.getAvailableFeedbackWidgets { _, _ in }
        waitForRequest("method=feedback")
    }

    /// A settings request and a health check that the configuration turned off are not
    /// sent with a yes either.
    func testGiveAllSendsNothingThatIsTurnedOff() {
        let config = undecidedConfig()
        config.disableHealthCheck = true
        config.disableSDKBehaviorSettingsUpdates = true
        let countly = start(config)
        countly.consent.giveAllConsents()
        waitForRequest("consent")
        settle()
        XCTAssertEqual(server.received.map(\.kind), ["begin_session", "consent"])
    }

    // MARK: - A no

    /// A no deletes the visit and sends only what a run without consent sends, once
    /// each. Later calls are ignored.
    func testCancelAllDeletesTheVisitAndSendsOnlyTheRefusal() {
        let countly = start(undecidedConfig())
        recordVisit(countly)
        XCTAssertEqual(countly.requestQueue.count, visitKinds.count, "the visit waits")
        countly.consent.cancelAllConsents()
        waitForRequest("location")
        recordVisit(countly)
        timerFires(countly)
        for kind in ["hc", "method=sc"] { waitForRequest(kind) }
        settle()

        XCTAssertEqual(server.queued.map(\.kind), ["consent", "location"])
        XCTAssertEqual(givenFeatures(server.received("consent").first), [])
        XCTAssertEqual(server.received("location").first?.parameters["location"] as? String, "")
        XCTAssertEqual(server.received("hc").count, 1)
        XCTAssertEqual(server.received("method=sc").count, 1)
        XCTAssertEqual(countly.events.recordedEvents(), [])
        XCTAssertEqual(storedKinds(countly), [])
        XCTAssertFalse(core(of: countly).modules.sessions.isSessionStarted)
    }

    /// What the features held, and what they are told after a no, does not come out
    /// with a later yes.
    func testCancelAllTheFeaturesForgetWhatTheyHold() throws {
        let config = undecidedConfig()
        config.city = "Tokyo"
        config.isoCountryCode = "JP"
        let countly = start(config)
        countly.events.recordEvent("deleted")
        countly.events.startEvent("timed")
        let view = try XCTUnwrap(countly.views.startView("Home"))
        countly.crashes.addCrashBreadcrumb("before the no")
        countly.crashes.setCrashSegmentation(["before the no": "1"])
        countly.userProfile.setCustomProperty("before_the_no", value: "1")
        countly.attribution.recordIndirectAttribution(["idfa": "before the no"])

        countly.consent.cancelAllConsents()
        countly.userProfile.setCustomProperty("after_the_no", value: "1")
        waitForRequest("location")
        server.forgetReceived()

        countly.consent.giveAllConsents()
        countly.events.endEvent("timed")
        countly.views.stopView(id: view)
        countly.crashes.recordError("handled")
        countly.events.recordEvent("after_the_yes")
        countly.requestQueue.attemptToSendStoredRequests()
        waitForRequest("events")
        settle()

        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "consent", "crash", "events"])
        XCTAssertNil(server.received("begin_session").first?.parameters["city"])
        let events = server.received("events").first?.events ?? []
        XCTAssertEqual(events.map { $0["key"] as? String }, ["after_the_yes"])
        XCTAssertEqual(events.first?["peid"] as? String ?? "", "", "no deleted event is named")
        XCTAssertEqual(events.first?["cvid"] as? String ?? "", "", "no deleted view is named")
        let crash = server.received("crash").first?.crash
        XCTAssertNil(crash?["_logs"], "no breadcrumb of before")
        XCTAssertNil(crash?["_custom"], "no segmentation of before")
        XCTAssertEqual(crash?["_view"] as? String, "", "no deleted view is named")
    }

    /// A view that a no deleted is not the first view of a later session.
    func testCancelAllTheNextSessionHasItsFirstView() {
        let countly = start(undecidedConfig())
        countly.views.startView("deleted")
        XCTAssertEqual(countly.events.recordedEvents().filter { $0.contains(#""start":1"#) }.count, 1)
        countly.consent.cancelAllConsents()
        countly.views.startView("ignored")
        countly.consent.giveAllConsents()
        countly.views.startView("first")
        countly.requestQueue.attemptToSendStoredRequests()
        waitForRequest("events")

        let views = server.received("events").flatMap(\.events).map { $0["segmentation"] as? [String: Any] ?? [:] }
        XCTAssertEqual(views.map { $0["name"] as? String }, ["first"])
        XCTAssertEqual(TestUtils.int(views.first?["start"]), 1)
    }
}
