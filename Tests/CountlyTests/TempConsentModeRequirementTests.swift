//
//  TempConsentModeRequirementTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// A consent requirement that the server turns on or off, and what works on the
/// request queue.
final class TempConsentModeRequirementTests: TempConsentModeTestCase {

    private var view = ""

    /// Starts without a consent requirement and has the server turn it on after some
    /// recording.
    private func startAndRequireConsent(_ settings: ServerConfigBuilder = ServerConfigBuilder()) -> CountlyInstance {
        let config = undecidedConfig()
        config.requiresConsent = false
        config.features = [.crashReporting]
        let countly = start(config)
        for kind in ["hc", "method=sc", "begin_session"] { waitForRequest(kind) }
        settle()
        countly.events.startEvent("timed")
        view = countly.views.startView("Home") ?? ""
        countly.events.recordEvent("before")
        countly.userProfile.setCustomProperty("not_saved", value: "yet")
        applySettings(settings.consentRequired(true), to: countly)
        settle()
        return countly
    }

    /// When the server starts to require consent, what was recorded before is sent, the
    /// session goes on, and what follows waits. A connection test that the same answer
    /// asks for does not run.
    func testTurnedOnTheRunGoesOnUndecided() {
        let countly = startAndRequireConsent(ServerConfigBuilder().armConnectionTest())
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "events", "user_details"])
        XCTAssertFalse(CrashHandlerInstaller.isCountlyExceptionHandler(NSGetUncaughtExceptionHandler()),
                       "no crash is written before the decision")

        server.forgetReceived()
        countly.events.endEvent("timed")
        countly.views.stopView(id: view)
        countly.crashes.recordError("after")
        timerFires(countly)
        core(of: countly).modules.connectionTest.runBatteryAndReport(
            serverConfigLatencyMs: 1, armedFor: nil, mergesAtArming: 0, serverURL: server.url)
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        XCTAssertEqual(storedKinds(countly), [])

        countly.consent.giveAllConsents()
        waitForRequest("consent")
        settle()
        XCTAssertEqual(server.received.map(\.kind), ["crash", "session_duration", "events", "consent"])
        XCTAssertEqual(server.received("events").first?.events.map { $0["key"] as? String }, ["timed", "[CLY]_view"])
        XCTAssertTrue(CrashHandlerInstaller.isCountlyExceptionHandler(NSGetUncaughtExceptionHandler()))
    }

    /// A requirement that arrives while the SDK still starts finds an undecided user too:
    /// what the start recorded before is sent, and what follows waits.
    func testTurnedOnDuringTheStart() {
        let settings = ServerConfigBuilder().consentRequired(true)
        server.answerSettings(settings)
        let config = undecidedConfig()
        config.requiresConsent = false
        let namespace = StorageNamespace(instanceName: config.instanceName)
        let logger = WaitingLogger(at: "session update timer scheduled") {
            KeyValueStore(namespace: namespace, logger: nil).serverConfig != nil
        }
        config.internalLogLevel = .debug
        config.loggerDelegate = logger
        let countly = start(config)
        XCTAssertTrue(logger.wasReached, "the answer arrived during the start")
        settle()
        waitForRequest("begin_session")
        countly.crashes.recordError("after")
        settle()
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session"])
        XCTAssertEqual(storedKinds(countly), [])

        countly.consent.giveAllConsents()
        waitForRequest("consent")
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "crash", "consent"])
    }

    /// A no after the server started to require consent sends the refusal only, and a
    /// settings request that was due.
    func testTurnedOnANoSendsOnlyTheRefusal() {
        let countly = startAndRequireConsent()
        server.forgetReceived()
        countly.crashes.recordError("after")
        for _ in 0..<2 { core(of: countly).serverConfig.fetch(config: core(of: countly).config) }
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])

        countly.consent.cancelAllConsents()
        for kind in ["location", "method=sc"] { waitForRequest(kind) }
        settle()
        XCTAssertEqual(server.queued.map(\.kind), ["consent", "location"])
        XCTAssertEqual(server.received.count, 3, "one settings request beside them, and no health check")
    }

    /// Log lines that the server gathers already are not uploaded for a user who has
    /// not decided, and are released with a yes.
    func testTurnedOnGatheredLogLinesWaitForTheConsent() {
        let countly = startAndRequireConsent(ServerConfigBuilder().armLogGathering(id: "gather", batchSize: 1000))
        countly.events.recordEvent("while undecided")
        core(of: countly).logGatherer.flushNow()
        settle()
        XCTAssertFalse(server.received("sdk_logs").contains { "\($0.parameters)".contains("while undecided") })

        countly.consent.giveAllConsents()
        waitUntil("the line to be uploaded") {
            core(of: countly).logGatherer.flushNow()
            return server.received("sdk_logs").contains { "\($0.parameters)".contains("while undecided") }
        }
        let events = server.received("events").flatMap(\.events).map { $0["key"] as? String }
        XCTAssertEqual(events.last, "while undecided", "the event itself was recorded")
    }

    /// When the server lifts the requirement, what waited is sent like after a yes, but
    /// without a consent state.
    func testTurnedOffWhatWaitsIsSent() {
        let config = undecidedConfig()
        config.requiresConsent = false
        let countly = start(config)
        waitForRequest("method=sc")
        waitForRequest("begin_session")
        settle()
        let lifted = ServerConfigBuilder().consentRequired(false)
        let release = server.holdNextSettingsAnswer(lifted)
        core(of: countly).serverConfig.fetch(config: core(of: countly).config)
        waitForRequest("method=sc", count: 2)
        core(of: countly).modules.consent.applyRequirementChange(to: true)

        countly.crashes.recordError("waiting")
        XCTAssertEqual(storedKinds(countly), [])
        release.signal()
        waitForSettings(lifted, in: countly)
        waitForRequest("crash")
        settle()
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "crash"])
        XCTAssertTrue(core(of: countly).modules.sessions.isSessionStarted)
    }

    /// A decision counts for its user only, also when the user changes while no consent
    /// is required. For the same user it counts again when the requirement returns.
    func testTurnedOnAgainTheDecisionBelongsToItsUser() {
        for isNextUser in [false, true] {
            let countly = start(undecidedConfig())
            countly.consent.giveAllConsents()
            waitForRequest("consent")
            applySettings(ServerConfigBuilder().consentRequired(false), to: countly)
            if isNextUser { countly.deviceID.changeWithoutMerge("next_user") }
            applySettings(ServerConfigBuilder().consentRequired(true), to: countly)
            countly.crashes.recordError("after")
            settle()
            XCTAssertEqual(server.received("crash").count, isNextUser ? 0 : 1)

            countly.consent.giveAllConsents()
            waitForRequest("crash")
            settle()
            XCTAssertEqual(server.received("crash").count, 1)
            endRun(countly)
        }
    }

    /// When the configuration gave all consents while none was required, a requirement
    /// of the server finds a decision, and the option changes nothing.
    func testTurnedOnAfterTheConfigurationGaveAllTheOptionChangesNothing() {
        var runs: [[String]] = []
        for isEnabled in [false, true] {
            let config = undecidedConfig()
            config.enableTempConsentMode = isEnabled
            config.requiresConsent = false
            config.enableAllConsents = true
            let countly = start(config)
            countly.crashes.recordError("before")
            applySettings(ServerConfigBuilder().consentRequired(true), to: countly)
            countly.crashes.recordError("after")
            waitForRequest("consent")
            settle()
            runs.append(server.queued.map(\.kind))
            endRun(countly)
        }
        XCTAssertEqual(runs[0], runs[1])
    }

    /// When the server requires consent after the configuration gave all of them, the
    /// next user has not decided, although the first one had a decision.
    func testTurnedOnAfterTheConfigurationGaveAllTheNextUserIsUndecided() {
        let config = undecidedConfig()
        config.requiresConsent = false
        config.enableAllConsents = true
        let countly = start(config)
        applySettings(ServerConfigBuilder().consentRequired(true), to: countly)
        waitForRequest("consent")
        countly.deviceID.changeWithoutMerge("next_user")
        settle()
        server.forgetReceived()

        countly.crashes.recordError("of the next user")
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        XCTAssertEqual(storedKinds(countly), [])
        countly.consent.giveAllConsents()
        waitForRequest("consent")
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "crash", "consent"])
    }

    // MARK: - The request queue

    /// Methods that work on the request queue reach what waits too.
    func testQueueMethodsReachWhatWaits() {
        let old = ["begin_session"] + visitKinds.dropLast()
        let cases: [String: (CountlyInstance) -> Void] = [
            "flush": { $0.requestQueue.flushQueues() },
            "remove": { $0.setNewAppKey("other"); $0.requestQueue.removeDifferentAppKeysFromQueue() },
            "replace": { $0.setNewAppKey("other"); $0.requestQueue.replaceAllAppKeysInQueueWithCurrentAppKey() }
        ]
        let expected = [
            "flush": ["consent"],
            "remove": ["begin_session", "consent"],
            "replace": old + ["events", "end_session", "begin_session", "consent"]
        ]
        for (name, work) in cases {
            let countly = start(undecidedConfig())
            recordVisit(countly)
            XCTAssertEqual(countly.requestQueue.queuedRequests().map { ReceivedRequest.kind(of: TestUtils.parseQuery($0)) }, old)
            work(countly)
            countly.consent.giveAllConsents()
            waitForRequest("consent")
            settle()
            XCTAssertEqual(server.queued.map(\.kind), expected[name], name)
            let appKeys = Set(server.queued.map { $0.parameters["app_key"] as? String })
            XCTAssertEqual(appKeys, [name == "flush" ? Self.appKey : "other"], name)
            endRun(countly)
        }
    }
}

/// Stops the thread that logs the given text until a condition holds, at most five
/// seconds.
private final class WaitingLogger: CountlyLoggerDelegate {
    private(set) var wasReached = false
    private let text: String
    private let condition: () -> Bool

    init(at text: String, until condition: @escaping () -> Bool) {
        self.text = text
        self.condition = condition
    }

    func internalLog(_ log: String, level: CountlyLogLevel) {
        guard !wasReached, log.contains(text) else { return }
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { usleep(1000) }
        wasReached = condition()
    }
}
