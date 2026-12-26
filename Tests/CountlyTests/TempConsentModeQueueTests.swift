//
//  TempConsentModeQueueTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// What waits in memory next to what an earlier run stored, and calls that are no
/// decision.
final class TempConsentModeQueueTests: TempConsentModeTestCase {

    // MARK: - Another start

    /// What was recorded without a decision ends with the run, also when the
    /// application halts the SDK in order.
    func testANewStartHasNothingOfAnUndecidedRun() {
        let first = start(undecidedConfig())
        recordVisit(first)
        let endOfFirstRun = now(first)
        letTimePass()
        first.halt()
        let second = start(undecidedConfig())
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        second.consent.giveAllConsents()
        waitForRequest("consent")

        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "consent"])
        XCTAssertTrue(server.queued.allSatisfy { $0.timestamp > endOfFirstRun })
    }

    /// Requests that an earlier run stored are sent while the user is undecided, and
    /// say nothing about what waits.
    func testTheRequestsOfAnEarlierRunAreSentWhileUndecided() {
        leaveRequestsOfAnEarlierRun(["first", "second", "third"])
        let countly = start(undecidedConfig())
        recordVisit(countly)
        countly.requestQueue.attemptToSendStoredRequests()
        waitForRequest("crash", count: 3)
        settle()

        XCTAssertEqual(server.received.map { $0.crash?["_name"] as? String }, ["first", "second", "third"])
        XCTAssertEqual(server.received.map { $0.parameters["rr"] as? String }, ["2", "1", "0"])
    }

    /// Events that an earlier run stored, and never put into a request, belong to that
    /// run: they are sent while the user is undecided, and a no does not delete them.
    func testTheEventsOfAnEarlierRunAreNotHeld() {
        for isReachable in [true, false] {
            let config = undecidedConfig()
            if isReachable {
                // the stored settings are read before the device ID
                config.requiresConsent = false
                config.sdkBehaviorSettings = ServerConfigBuilder().consentRequired(true).json()
            }
            let namespace = StorageNamespace(instanceName: config.instanceName)
            KeyValueStore(namespace: namespace, logger: nil).recordedEvents = [#"{"key":"earlier","count":1,"timestamp":1700000000000}"#]
            server.isReachable = isReachable
            let countly = start(config)
            countly.events.recordEvent("waits")
            if isReachable {
                waitForRequest("events")
                settle()
                XCTAssertEqual(server.received.flatMap(\.events).map { $0["key"] as? String }, ["earlier"])
                XCTAssertEqual(server.received.map { $0.parameters["device_id"] as? String }, [Self.deviceID])
                XCTAssertEqual(storedKeys(countly), (keysWithoutUserData + [PersistencyKey.serverConfig]).sorted())
            } else {
                countly.consent.cancelAllConsents()
                XCTAssertEqual(storedKinds(countly), ["events", "consent", "location"])
                XCTAssertFalse("\(storedRequests(countly))".contains("waits"))
            }
            endRun(countly)
        }
    }

    /// A no does not delete the requests that an earlier run stored.
    func testANoKeepsTheRequestsOfAnEarlierRun() {
        leaveRequestsOfAnEarlierRun(["first", "second"])
        server.isReachable = false
        let countly = start(undecidedConfig())
        recordVisit(countly)
        XCTAssertEqual(storedErrors(countly), ["first", "second"])
        XCTAssertEqual(countly.requestQueue.count, 2 + visitKinds.count, "the visit waits")
        countly.consent.cancelAllConsents()
        XCTAssertEqual(storedErrors(countly), ["first", "second", "consent", "location"])
    }

    // MARK: - Limits

    /// As many requests wait as the request queue holds, the newest ones, and the
    /// health check reports the dropped ones.
    func testLimitTheNewestRequestsWait() {
        let config = undecidedConfig()
        config.storedRequestsLimit = 4
        let countly = start(config)
        for name in ["1", "2", "3", "4", "5"] { countly.crashes.recordError(name) }
        XCTAssertEqual(countly.requestQueue.count, 4)
        countly.consent.giveAllConsents()
        waitForRequest("hc")
        waitForRequest("consent")

        XCTAssertEqual(reportedLogCodes()["w310"], 2)
        XCTAssertEqual(server.received("crash").map { $0.crash?["_name"] as? String }.suffix(3), ["3", "4", "5"])
        XCTAssertEqual(server.received("begin_session").count, 0)
    }

    /// What waited and what was stored share the room of the request queue once the
    /// user says yes, or the server lifts the requirement, and the oldest go.
    func testLimitTheOldestStoredRequestsMakeRoom() {
        for isGiven in [true, false] {
            leaveRequestsOfAnEarlierRun(["old 1", "old 2", "old 3"])
            server.isReachable = false
            let config = undecidedConfig()
            config.storedRequestsLimit = 4
            let countly = start(config)
            for name in ["1", "2"] { countly.crashes.recordError(name) }
            XCTAssertEqual(countly.requestQueue.count, 6, "both lists")
            if isGiven {
                countly.consent.giveAllConsents()
            } else {
                core(of: countly).modules.consent.applyRequirementChange(to: false)
            }
            XCTAssertEqual(storedErrors(countly), isGiven ? ["begin_session", "1", "2", "consent"] : ["old 3", "begin_session", "1", "2"])
            XCTAssertGreaterThanOrEqual(logCodeCount("w310", of: countly), 2)
            endRun(countly)
        }
    }

    // MARK: - All or nothing

    /// A call for some of the features, or a list of some in the configuration, decides
    /// nothing and is reported.
    func testSingleFeaturesDecideNothing() {
        let config = undecidedConfig()
        config.consents = ConsentFeature.allCases.dropLast()
        let countly = start(config)
        recordVisit(countly)
        countly.consent.createFeatureGroup("some", features: [.events, .sessions])
        countly.consent.giveConsent(for: .events)
        countly.consent.giveConsent(for: [.events, .sessions])
        countly.consent.setConsentFeatureGroup("some", given: true)
        countly.consent.cancelConsent(for: .events)
        countly.consent.cancelConsent(for: [.events, .sessions])
        countly.consent.setConsentFeatureGroup("some", given: false)
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])

        countly.consent.giveAllConsents()
        waitForRequest("consent")
        waitForRequest("hc")
        XCTAssertEqual(reportedLogCodes()["w402"], 7)
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session"] + visitKinds + ["consent"])
    }

    /// After the decision a call for some of the features is still ignored, and one
    /// that names them all counts as all.
    func testEveryFeatureByNameCountsAsAll() {
        let countly = start(undecidedConfig())
        recordVisit(countly)
        countly.consent.giveConsent(for: ConsentFeature.allCases.reversed())
        waitForRequest("consent")
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session"] + visitKinds + ["consent"])

        countly.consent.cancelConsent(for: .crashReporting)
        countly.crashes.recordError("after the ignored call")
        waitForRequest("crash", count: 2)
        XCTAssertEqual(server.received("consent").count, 1)
        XCTAssertTrue(countly.consent.hasConsent(for: .crashReporting))

        countly.consent.createFeatureGroup("everything", features: ConsentFeature.allCases)
        countly.consent.setConsentFeatureGroup("everything", given: false)
        waitForRequest("consent", count: 2)
        countly.crashes.recordError("after the no")
        settle()
        XCTAssertEqual(givenFeatures(server.received("consent").last), [])
        XCTAssertEqual(server.received("crash").count, 2)
    }

    // MARK: - What the health check and the gathered log lines tell

    /// The health check counts no calls of a feature before the decision, but does
    /// count what is no feature's own.
    func testTheHealthCheckReportsNoCallsOfTheUndecidedTime() {
        let countly = start(undecidedConfig())
        countly.events.recordEvent("purchase")
        countly.views.startView("Home")
        countly.views.stopView(name: "never started")
        countly.addDirectRequest(["app_key": "reserved"])
        countly.consent.giveAllConsents()
        waitForRequest("hc")

        let report = server.received("hc").first?.parameters["hc"] as? [String: Any]
        XCTAssertEqual(report?["fu"] as? [String: [String: Int]], [:])
        XCTAssertEqual(reportedLogCodes(), [HealthLogCode.invalidValue: 1])
    }

    /// A block that the application registers for the moment when the queue is empty
    /// does not run while requests wait in memory.
    func testAQueueFlushBlockRunsOnceNothingWaits() {
        let countly = start(undecidedConfig())
        let runCount = Recorded(0)
        countly.requestQueue.addQueueFlushRunnable { runCount.value += 1 }
        countly.requestQueue.attemptToSendStoredRequests()
        settle()
        XCTAssertEqual(runCount.value, 0)

        countly.consent.giveAllConsents()
        waitUntil("the block to run") { runCount.value == 1 }
        XCTAssertEqual(server.queued.first?.kind, "begin_session")
    }

    /// The health counters of an earlier run stay stored until the user decides, so
    /// they are not lost when the application ends without a decision.
    func testTheHealthCountersOfAnEarlierRunWaitForTheDecision() {
        let namespace = StorageNamespace(instanceName: plainConfig().instanceName)
        let stored = ["MU": ["crashes": ["record:a": 1]]]
        KeyValueStore(namespace: namespace, logger: nil).healthCheckState = stored
        let undecided = start(undecidedConfig())
        undecided.views.stopView(name: "never started")
        for module in core(of: undecided).modules.all { module.didEnterBackground() }
        _ = core(of: undecided).healthTracker.pendingCounts
        let kept = core(of: undecided).keyValueStore.healthCheckState
        XCTAssertEqual(kept as NSDictionary?, stored as NSDictionary)
        undecided.halt()
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])

        start(plainConfig())
        waitForRequest("hc")
        let report = server.received("hc").first?.parameters["hc"] as? [String: Any]
        XCTAssertEqual((report?["fu"] as? [String: [String: Int]])?["crashes"]?["record:a"], 1)
    }

    /// Log lines gathered before the decision are uploaded after a yes and deleted with
    /// a no.
    func testGatheredLogLinesAreUploadedOnlyWithAYes() {
        for isGiven in [true, false] {
            let settings = ServerConfigBuilder().tracking(true).armLogGathering(id: "gather", batchSize: 1000)
            server.answerSettings(settings)
            let countly = start(undecidedConfig())
            recordVisit(countly)
            decide(isGiven, countly)
            waitForSettings(settings, in: countly)
            if !isGiven { countly.consent.giveAllConsents() }
            countly.events.recordEvent("later")
            // the lines are uploaded in the order they were logged
            waitUntil("a later line to be uploaded") {
                core(of: countly).logGatherer.flushNow()
                return uploadedLines.contains("later")
            }
            XCTAssertEqual(uploadedLines.contains("purchase"), isGiven, "after a \(isGiven ? "yes" : "no")")
            endRun(countly)
        }
    }
    /// The gathered log lines the server has.
    private var uploadedLines: String { server.received("sdk_logs").map { "\($0.parameters)" }.joined() }
}
