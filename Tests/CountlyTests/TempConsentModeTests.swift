//
//  TempConsentModeTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// The temporary consent mode before the user decides: everything is recorded, and
/// nothing leaves the memory of the application.
final class TempConsentModeTests: TempConsentModeTestCase {

    // MARK: - Nothing changes without a reason to wait

    /// Without the option, what is recorded before the consent is ignored.
    func testWithoutTheOptionCallsBeforeTheConsentAreIgnored() {
        server.isReachable = false
        let config = undecidedConfig()
        config.enableTempConsentMode = false
        let countly = start(config)
        recordVisit(countly)
        XCTAssertEqual(storedKinds(countly), ["consent", "location"])

        countly.consent.giveAllConsents()
        XCTAssertEqual(storedKinds(countly), ["consent", "location", "begin_session", "consent"])
        XCTAssertEqual(countly.events.recordedEvents(), [])
    }

    /// The option changes nothing while consent is not required, nor when the
    /// configuration gives the consent for every feature, all at once or by name, also
    /// when it is the stored settings that require it: the start logs the same steps,
    /// and the same requests are stored.
    func testWithoutAnUndecidedUserTheOptionChangesNothing() {
        let setups: [String: (CountlyConfig) -> Void] = [
            "consent is not required": { $0.requiresConsent = false },
            "the configuration gives all consents": { $0.enableAllConsents = true },
            "the configuration names every feature": { $0.consents = ConsentFeature.allCases },
            "the configuration gives what the stored settings require": {
                $0.requiresConsent = false
                $0.sdkBehaviorSettings = ServerConfigBuilder().consentRequired(true).json()
                $0.enableAllConsents = true
            }
        ]
        for (name, setUp) in setups {
            var steps: [Set<String>] = []
            var requests: [[String]] = []
            for isEnabled in [false, true] {
                leaveRequestsOfAnEarlierRun(["earlier"])
                server.isReachable = false
                let config = undecidedConfig()
                let logger = StepsLogger(instanceName: config.instanceName ?? "")
                config.enableTempConsentMode = isEnabled
                config.loggerDelegate = logger
                config.internalLogLevel = .verbose
                setUp(config)
                let countly = start(config)
                steps.append(logger.steps)
                recordVisit(countly)
                countly.suspend()
                requests.append(storedRequests(countly).map(comparable))
                endRun(countly)
            }
            XCTAssertFalse(steps[0].isEmpty, name)
            XCTAssertEqual(steps[0].symmetricDifference(steps[1]), [], name)
            XCTAssertGreaterThan(requests[0].count, 1, name)
            XCTAssertEqual(requests[0], requests[1], name)
        }
    }

    // MARK: - Undecided

    /// Nothing is sent and nothing recorded is stored, whatever the application and
    /// the system do, until the application is terminated.
    func testUndecidedNothingLeavesAndNothingRecordedIsStored() {
        let countly = start(undecidedConfig())
        recordVisit(countly)
        countly.events.startEvent("timed")
        countly.userProfile.setCustomProperty("not_saved", value: "yet")
        timerFires(countly)
        for module in core(of: countly).modules.all { module.didEnterBackground() }
        for module in core(of: countly).modules.all { module.didEnterForeground() }
        countly.requestQueue.attemptToSendStoredRequests()

        for moment in ["while the application runs", "once it is terminated"] {
            if moment != "while the application runs" { postTermination() }
            _ = core(of: countly).healthTracker.pendingCounts
            settle()
            XCTAssertEqual(server.received.map(\.kind), [], moment)
            XCTAssertEqual(storedKinds(countly), [], moment)
            XCTAssertEqual(storedKeys(countly), keysWithoutUserData, moment)
            let pendingFile = pendingFileURL(core(of: countly).namespace).path
            XCTAssertFalse(FileManager.default.fileExists(atPath: pendingFile), moment)
        }
        XCTAssertEqual(core(of: countly).keyValueStore.deviceID, Self.deviceID)
    }

    /// The application is told that no consent is given, for a feature and a group.
    func testUndecidedNoFeatureHasConsent() {
        let countly = start(undecidedConfig())
        countly.consent.createFeatureGroup("some", features: [.events, .sessions])
        countly.events.recordEvent("recorded")
        XCTAssertEqual(countly.events.recordedEvents().count, 1)
        XCTAssertEqual(ConsentFeature.allCases.filter { countly.consent.hasConsent(for: $0) }, [])
        XCTAssertFalse(countly.consent.hasConsent(forGroup: "some"))

        countly.consent.giveAllConsents()
        XCTAssertEqual(ConsentFeature.allCases.filter { !countly.consent.hasConsent(for: $0) }, [])
        XCTAssertTrue(countly.consent.hasConsent(forGroup: "some"))
    }

    /// What the configuration gives a feature once, at the start, counts for what is
    /// recorded before the decision.
    func testUndecidedValuesOfTheConfigurationCount() {
        let config = undecidedConfig()
        config.city = "Tokyo"
        config.isoCountryCode = "JP"
        config.providedUserProperties = ["plan": "free"]
        config.crashSegmentation = ["build": "nightly"]
        config.globalViewSegmentation = ["theme": "dark"]
        let countly = start(config)
        countly.crashes.recordError("handled")
        countly.views.startView("Home")
        countly.consent.giveAllConsents()
        waitForRequest("consent")

        let details = server.received("user_details").first?.parameters["user_details"] as? [String: Any]
        XCTAssertEqual(details?["custom"] as? [String: String], ["plan": "free"])
        XCTAssertEqual(server.received("begin_session").first?.parameters["city"] as? String, "Tokyo")
        XCTAssertEqual(server.received("begin_session").first?.parameters["country_code"] as? String, "JP")
        XCTAssertNotNil(server.received("begin_session").first?.parameters["metrics"])
        let segmentation = server.received("crash").first?.crash?["_custom"] as? [String: Any]
        XCTAssertEqual(segmentation?["build"] as? String, "nightly")
        let view = server.received("events").first?.events.first?["segmentation"] as? [String: Any]
        XCTAssertEqual(view?["theme"] as? String, "dark")
    }

    /// A crash that ends the application before the decision leaves nothing, and the
    /// next user has not decided either.
    func testUndecidedACrashLeavesNothing() {
        let config = undecidedConfig()
        config.features = [.crashReporting]
        let countly = start(config)
        XCTAssertFalse(hasCrashHandler, "no handler before the decision")
        countly.consent.giveAllConsents()
        XCTAssertTrue(hasCrashHandler, "a yes starts the crash reporting")
        waitForRequest("consent")

        countly.deviceID.changeWithoutMerge("next_user")
        XCTAssertFalse(hasCrashHandler, "the next user has not decided")
        waitUntil("the session end of the previous user to be sent") { storedKinds(countly) == [] }
        reportAutoDetectedCrash(on: countly)
        XCTAssertEqual(storedKinds(countly), [])

        countly.crashes.recordError("handled")
        countly.consent.giveAllConsents()
        waitForRequest("consent", count: 2)
        settle()
        XCTAssertEqual(server.received("crash").map { $0.crash?["_name"] as? String }, ["handled"])
    }

    /// Requests that the application builds itself, metrics and attribution wait as
    /// well.
    func testUndecidedCustomRequestsAndMetricsAreRecorded() {
        let countly = start(undecidedConfig())
        countly.recordMetrics(["_app_version": "9.9"])
        countly.addDirectRequest(["mine": "1"])
        countly.requestQueue.store("app_key=appkey&device_id=deviceId&aid=verbatim")
        countly.attribution.recordIndirectAttribution(["idfa": "id"])
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        XCTAssertEqual(storedKinds(countly), [])

        countly.consent.giveAllConsents()
        waitForRequest("consent")
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "metrics", "dr", "aid", "aid", "consent"])
    }

    /// A requirement that the stored behavior settings carry leaves the user undecided
    /// from the start.
    func testUndecidedByARequirementOfTheStoredSettings() {
        let settings = ServerConfigBuilder().consentRequired(true)
        let config = undecidedConfig()
        config.requiresConsent = false
        config.sdkBehaviorSettings = settings.json()
        server.answerSettings(settings)
        let countly = start(config)
        recordVisit(countly)
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        XCTAssertEqual(storedKeys(countly), (keysWithoutUserData + [PersistencyKey.serverConfig]).sorted())

        countly.consent.giveAllConsents()
        waitForRequest("consent")
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session"] + visitKinds + ["consent"])
    }

    /// Every instance decides for itself: what waits in one does not hold another one
    /// back, and a refusal in one deletes nothing of another one.
    func testUndecidedIsOnlyTheInstanceThatHasTheOption() {
        let undecided = start(undecidedConfig())
        let otherConfig = baseConfig(instanceName: "other-" + uniqueInstanceName())
        otherConfig.host = server.url
        otherConfig.deviceID = "other"
        let other = start(otherConfig)
        undecided.crashes.recordError("waits")
        other.crashes.recordError("is sent")
        waitForRequest("crash")
        settle()
        XCTAssertEqual(Set(server.received.map { $0.parameters["device_id"] as? String }), ["other"])

        server.isReachable = false
        other.crashes.recordError("is kept")
        undecided.consent.cancelAllConsents()
        XCTAssertEqual(storedErrors(other), ["is kept"])
        XCTAssertEqual(storedErrors(undecided), ["consent", "location"])
    }

    // MARK: - Helpers

    /// Whether the uncaught exception handler of the SDK is installed.
    private var hasCrashHandler: Bool {
        CrashHandlerInstaller.isCountlyExceptionHandler(NSGetUncaughtExceptionHandler())
    }

    /// Tells the SDK that the system ends the application.
    private func postTermination() {
        #if os(macOS)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #elseif os(iOS) || os(tvOS) || os(visionOS)
        NotificationCenter.default.post(name: UIApplication.willTerminateNotification, object: nil)
        #endif
    }

    /// A request without the values that differ between two runs, such as times and
    /// random IDs.
    private func comparable(_ request: [String: Any]) -> String {
        var kept = request
        for key in ["timestamp", "session_duration", "hour", "dow"] { kept[key] = nil }
        if let crash = kept["crash"] as? [String: Any] { kept["crash"] = crash["_name"] }
        kept["events"] = (request["events"] as? [[String: Any]])?.map {
            "\($0["key"] ?? "") \(describe($0["segmentation"] ?? ""))"
        }
        return describe(kept)
    }

    /// A value as text that does not depend on the order of dictionaries.
    private func describe(_ value: Any) -> String {
        guard let dictionary = value as? [String: Any] else { return "\(value)" }
        return dictionary.sorted { $0.key < $1.key }.map { "\($0.key)=\(describe($0.value))" }.joined(separator: ", ")
    }
}

/// Keeps which steps of the SDK log on the main thread, where the steps of a start
/// follow each other.
private final class StepsLogger: CountlyLoggerDelegate {
    private(set) var steps: Set<String> = []
    private let instanceName: String

    init(instanceName: String) {
        self.instanceName = instanceName
    }

    func internalLog(_ log: String, level: CountlyLogLevel) {
        guard Thread.isMainThread, let step = log.split(separator: ",").first else { return }
        steps.insert(step.replacingOccurrences(of: instanceName, with: ""))
    }
}
