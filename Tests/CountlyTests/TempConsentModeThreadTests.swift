//
//  TempConsentModeThreadTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// Decisions, other users and crashes that come from another thread in the middle of
/// a call.
final class TempConsentModeThreadTests: TempConsentModeTestCase {

    /// A decision or another user that comes from another thread in the middle of a
    /// call counts before or after the whole call, so nothing of the call is left for
    /// later.
    func testADecisionOnAnotherThreadLeavesNothingOfTheCallItInterrupts() {
        let calls: [String: (CountlyInstance) -> Void] = [
            "event segmentation detail as recorded": { $0.events.recordEvent("late") },
            "crash recorded, crashName": { $0.crashes.recordError("late") },
            "start segmentation will be merged": { $0.views.startView("late", segmentation: ["a": 1]) },
            "metrics request is being prepared": { $0.recordMetrics(["late": "1"]) },
            "direct request is being queued": { $0.addDirectRequest(["late": "1"]) },
            "direct attribution request is being queued": {
                $0.attribution.recordDirectAttribution(campaignType: "countly", campaignData: #"{"cid":"late"}"#)
            },
            "serialized user details request will be sent": {
                $0.userProfile.setCustomProperty("late", value: "1")
                $0.userProfile.save()
            },
            "breadcrumb text detail": { $0.crashes.addCrashBreadcrumb("late") },
            "location recording detail": { $0.location.recordLocation(city: "late", isoCountryCode: "JP") }
        ]
        let decisions: [String: (CountlyInstance) -> Void] = [
            "a no": { $0.consent.cancelAllConsents() },
            "another user": { $0.deviceID.changeWithoutMerge("next_user") }
        ]
        for (text, call) in calls {
            for (name, decide) in decisions {
                var countly: CountlyInstance!
                let interruption = MidCallInterruption(at: text) { decide(countly) }
                let config = undecidedConfig()
                config.internalLogLevel = .verbose
                config.loggerDelegate = interruption
                countly = start(config)
                call(countly)
                XCTAssertEqual(interruption.finished.wait(timeout: .now() + patience), .success, "\(text), \(name)")
                assertNothingLate(of: countly, "\(text), \(name)")
            }
        }
    }

    /// The crash filter of the application runs without holding a decision back, and an
    /// error whose filter ran during a no is not recorded.
    func testADecisionDuringTheCrashFilterCountsForItsError() {
        for name in ["a no", "another user"] {
            var countly: CountlyInstance!
            let decision = MidCallInterruption(at: "") {
                if name == "a no" {
                    countly.consent.cancelAllConsents()
                } else {
                    countly.deviceID.changeWithoutMerge("next_user")
                }
            }
            var hadFinished: DispatchTimeoutResult?
            let config = undecidedConfig()
            config.crashes.crashFilterCallback = { crash in
                guard crash.crashDescription == "late" else { return false }
                decision.run()
                hadFinished = decision.finished.wait(timeout: .now())
                return false
            }
            countly = start(config)
            countly.crashes.recordError("late")
            XCTAssertEqual(hadFinished, .success, "the decision did not wait for the filter, \(name)")
            assertNothingLate(of: countly, name)
        }
    }

    /// An error of the previous user is dropped when the user changes during its crash
    /// filter, and the breadcrumbs of the next user stay.
    func testADroppedErrorLeavesTheBreadcrumbsOfTheNextUser() {
        let countly = changeTheUserDuringAnError()
        countly.crashes.recordError("of the next user")
        countly.consent.giveAllConsents()
        waitForRequest("crash")
        settle()
        XCTAssertEqual(server.received("crash").map { $0.crash?["_logs"] as? String }, ["of the next user"])
    }

    #if os(iOS) || os(visionOS) || os(macOS)
    /// A dropped error asks for no content for the next user, and an error of that user
    /// does.
    func testADroppedErrorIsNoContentTriggerForTheNextUser() {
        let settings = ServerConfigBuilder().contentTriggers(["e": [ContentTriggerKey.crash]])
        server.answerSettings(settings)
        let countly = changeTheUserDuringAnError()
        countly.consent.giveAllConsents()
        countly.content.enterContentZone()
        waitForSettings(settings, in: countly)
        // the SDK stores a time for each trigger that made it ask for content
        let store = core(of: countly).keyValueStore
        XCTAssertEqual(store.contentTriggerGaps.count, 0, "the error of the previous user")

        countly.crashes.recordError("of the next user")
        waitUntil("the error to ask for content") { store.contentTriggerGaps.count == 1 }
    }
    #endif

    /// Starts undecided and records an error, during whose crash filter the user changes
    /// and a breadcrumb of the next user is recorded.
    private func changeTheUserDuringAnError() -> CountlyInstance {
        var countly: CountlyInstance!
        let config = undecidedConfig()
        config.crashes.crashFilterCallback = { crash in
            guard crash.crashDescription == "of the previous user" else { return false }
            countly.deviceID.changeWithoutMerge("next_user")
            countly.crashes.addCrashBreadcrumb("of the next user")
            return false
        }
        countly = start(config)
        countly.crashes.recordError("of the previous user")
        return countly
    }

    /// A decision that another thread makes while the SDK still starts counts. It is
    /// not written into the configuration object of the application, which can start
    /// another instance with it.
    func testADecisionDuringTheStartCounts() {
        for isGiven in [true, false] {
            let config = undecidedConfig()
            let countly = Countly.instance(named: config.instanceName ?? "")
            let interruption = MidCallInterruption(at: "networking configuration in effect") { [self] in
                decide(isGiven, countly)
            }
            config.internalLogLevel = .verbose
            config.loggerDelegate = interruption
            start(config)
            XCTAssertEqual(interruption.finished.wait(timeout: .now() + patience), .success)
            waitForRequest(isGiven ? "consent" : "location")
            settle()
            XCTAssertEqual(server.queued.map(\.kind), isGiven ? ["begin_session", "consent"] : ["consent", "location"])

            server.forgetReceived()
            config.instanceName = "second-" + uniqueInstanceName()
            config.loggerDelegate = nil
            let second = start(config)
            second.crashes.recordError("waits")
            settle()
            XCTAssertEqual(server.received.map(\.kind), [], "the second instance is undecided")
            XCTAssertEqual(second.requestQueue.count, 2)
            endRun(countly)
        }
    }

    /// Asserts that nothing named "late" is stored, or sent after a yes.
    private func assertNothingLate(of countly: CountlyInstance, _ message: String) {
        XCTAssertEqual(storedRequests(countly).filter { "\($0)".contains("late") }.count, 0, message)
        countly.consent.giveAllConsents()
        countly.views.stopView(name: "late")
        countly.crashes.recordError("handled")
        countly.requestQueue.attemptToSendStoredRequests()
        waitForRequest("begin_session")
        waitForRequest("crash")
        settle()
        let late = server.received.filter { "\($0.parameters)".contains("late") }.map(\.kind)
        XCTAssertEqual(late, [], message)
        endRun(countly)
    }

    /// The report of a crash that ends the application does not wait for a call of
    /// another thread, which may never go on.
    func testACrashIsReportedWhileAnotherThreadRecords() {
        let logger = StoppingLogger(at: "event segmentation detail as recorded")
        let config = undecidedConfig()
        config.features = [.crashReporting]
        config.internalLogLevel = .verbose
        config.loggerDelegate = logger
        let countly = start(config)
        countly.consent.giveAllConsents()
        waitForRequest("consent")
        settle()
        server.isReachable = false

        let recorded = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            countly.events.recordEvent("on another thread")
            recorded.signal()
        }
        XCTAssertEqual(logger.hasStopped.wait(timeout: .now() + patience), .success)
        reportAutoDetectedCrash(on: countly)
        logger.release.signal()
        XCTAssertEqual(recorded.wait(timeout: .now() + patience), .success)
        XCTAssertEqual(logger.result, .success, "the crash was reported while the call still stood")
        XCTAssertTrue(storedKinds(countly).contains("crash"))
    }
}

/// Stops the thread that logs the given text until it is released, at most two
/// seconds.
private final class StoppingLogger: CountlyLoggerDelegate {
    let hasStopped = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private(set) var result: DispatchTimeoutResult?
    private let text: String

    init(at text: String) {
        self.text = text
    }

    func internalLog(_ log: String, level: CountlyLogLevel) {
        guard result == nil, log.contains(text) else { return }
        hasStopped.signal()
        result = release.wait(timeout: .now() + 2)
    }
}
