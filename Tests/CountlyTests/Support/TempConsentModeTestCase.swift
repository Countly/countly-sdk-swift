//
//  TempConsentModeTestCase.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// Base class for the temporary consent mode: a mock server, a visit to record, and
/// what the server and the device have of it.
class TempConsentModeTestCase: CountlyBaseTestCase {

    private(set) var server = MockCountlyServer()

    /// The name of the instance, the same for every start of one test.
    private var instanceName = ""

    /// The instances of the test, those that are halted included.
    private var instances: [CountlyInstance] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        try skipUnlessNetworkIsInterceptable()
    }

    override func setUp() {
        super.setUp()
        // the first start of a process would take the state from the test host
        AppState.startObserving()
        AppState.setActive(true)
        instances = []
        prepareRun()
    }

    /// Gives the next run a name and a server of its own.
    private func prepareRun() {
        instanceName = uniqueInstanceName()
        server = MockCountlyServer()
        server.install()
    }

    // MARK: - Starting

    /// A configuration whose requests go to the mock server, with automatic sessions
    /// and without a consent requirement.
    func plainConfig() -> CountlyConfig {
        let config = baseConfig(instanceName: instanceName)
        config.host = server.url
        config.manualSessionHandling = false
        return config
    }

    /// A configuration that requires consent and has the temporary consent mode on.
    func undecidedConfig() -> CountlyConfig {
        let config = plainConfig()
        config.requiresConsent = true
        config.enableTempConsentMode = true
        return config
    }

    @discardableResult
    override func start(_ config: CountlyConfig) -> CountlyInstance {
        let instance = super.start(config)
        instances.append(instance)
        return instance
    }

    /// Ends the run and erases everything, so that a test can start over.
    func endRun(_ countly: CountlyInstance) {
        countly.halt(clearStorage: true)
        settle()
        prepareRun()
    }

    /// Stores what an app without the option records in a run while the server can
    /// not be reached, and ends that run.
    func leaveRequestsOfAnEarlierRun(_ errors: [String]) {
        server.isReachable = false
        let config = plainConfig()
        config.manualSessionHandling = true
        let countly = start(config)
        errors.forEach { countly.crashes.recordError($0) }
        countly.halt()
        settle()
        server.isReachable = true
    }

    // MARK: - Recording

    /// Records one of each kind of thing an app reports in a visit.
    func recordVisit(_ countly: CountlyInstance) {
        countly.views.startView("Home")
        countly.events.recordEvent("purchase", segmentation: ["item": "book"])
        countly.userProfile.setCustomProperty("tier", value: "gold")
        countly.userProfile.save()
        countly.crashes.addCrashBreadcrumb("opened the cart")
        countly.crashes.recordError("handled")
        countly.attribution.recordDirectAttribution(campaignType: "countly", campaignData: #"{"cid":"spring"}"#)
        countly.events.recordEvent("not_sent_yet")
    }

    /// What `recordVisit` puts into the request queue after the begin of the session,
    /// once its last event is sent too.
    let visitKinds = ["events", "user_details", "crash", "campaign_id", "events"]

    /// Lets the clock go on, so that what is recorded from now on has a later timestamp.
    func letTimePass() { TestUtils.pump(0.02) }

    /// The present in milliseconds on the clock of the SDK, which gives no two records
    /// the same time.
    func now(_ countly: CountlyInstance) -> Int64 { core(of: countly).clock.nowMs() }

    /// Runs what the timer of the SDK runs.
    func timerFires(_ countly: CountlyInstance) { core(of: countly).modules.sessions.onUpdateTimer() }

    /// Says yes or no for all features.
    func decide(_ isGiven: Bool, _ countly: CountlyInstance) {
        if isGiven {
            countly.consent.giveAllConsents()
        } else {
            countly.consent.cancelAllConsents()
        }
    }

    // MARK: - What the server has

    /// Returns once the requests that are on their way have arrived.
    func settle() {
        drainMainQueue()
        let session = URLSession(configuration: MockURLProtocol.sessionConfiguration())
        for _ in 0..<3 {
            let answered = DispatchSemaphore(value: 0)
            session.dataTask(with: URL(string: "https://settle.invalid/settle")!) { _, _, _ in answered.signal() }.resume()
            _ = answered.wait(timeout: .now() + 10)
        }
        session.finishTasksAndInvalidate()
        drainMainQueue()
    }

    /// Returns once what waits on the main queue has run.
    func drainMainQueue() {
        let drained = expectation(description: "the main queue is drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 10)
    }

    /// How long to wait for what has to come. A test that already failed does not
    /// wait long for the rest.
    var patience: TimeInterval { (testRun?.totalFailureCount ?? 0) == 0 ? TestUtils.asyncTimeout : 0.3 }

    /// Waits until a condition holds.
    ///
    /// A request that joins the queue at the moment the queue finishes waits for the
    /// next call or timer tick, so after a silence the queue is asked to go on.
    func waitUntil(_ description: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        var goOnAt = Date().addingTimeInterval(1)
        TestUtils.waitUntil(description, timeout: patience, file: file, line: line) {
            if Date() > goOnAt {
                goOnAt = Date().addingTimeInterval(1)
                for instance in instances where instance.isStarted { core(of: instance).network.proceedOnQueue() }
            }
            return condition()
        }
    }

    /// Waits until the server has as many requests of a kind as given.
    func waitForRequest(_ kind: String, count: Int = 1, file: StaticString = #filePath, line: UInt = #line) {
        waitUntil("\(count) \(kind) to arrive", file: file, line: line) { server.received(kind).count >= count }
    }

    /// The log codes the health check reports, with their counts.
    func reportedLogCodes() -> [String: Int] {
        let report = server.received("hc").first?.parameters["hc"] as? [String: Any]
        return report?["lc"] as? [String: Int] ?? [:]
    }

    /// The names of the features whose consent a consent request says is given.
    func givenFeatures(_ request: ReceivedRequest?) -> [String] {
        let consents = request?.parameters["consent"] as? [String: Bool]
        return consents?.filter { $0.value }.keys.sorted() ?? ["no consent request"]
    }

    let everyFeature = ConsentFeature.allCases.map(\.wireName).sorted()

    // MARK: - What the device has

    /// The requests in the database, as a run that starts now would find them.
    func storedRequests(_ countly: CountlyInstance) -> [[String: Any]] {
        let core = core(of: countly)
        core.requestQueueStore.saveSync()
        return databaseRows(core.namespace).map(TestUtils.parseQuery)
    }

    func storedKinds(_ countly: CountlyInstance) -> [String] {
        storedRequests(countly).map { ReceivedRequest.kind(of: $0) }
    }

    /// The names of the errors in the stored requests, and what the others are about.
    func storedErrors(_ countly: CountlyInstance) -> [String] {
        storedRequests(countly).map { ($0["crash"] as? [String: Any])?["_name"] as? String ?? ReceivedRequest.kind(of: $0) }
    }

    /// The keys this instance has in the standard user defaults, without its suffix.
    func storedKeys(_ countly: CountlyInstance) -> [String] {
        let suffix = "_" + core(of: countly).namespace.suffix
        return UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasSuffix(suffix) }
            .map { String($0.dropLast(suffix.count)) }
            .sorted()
    }

    /// The device ID and whether the application gave it.
    let keysWithoutUserData = [PersistencyKey.isCustomDeviceID, PersistencyKey.storedDeviceID]

    /// Has the running SDK fetch the given behavior settings and returns once they
    /// are applied.
    func applySettings(_ settings: ServerConfigBuilder, to countly: CountlyInstance,
                       file: StaticString = #filePath, line: UInt = #line) {
        server.answerSettings(settings)
        core(of: countly).serverConfig.fetch(config: core(of: countly).config)
        waitForSettings(settings, in: countly, file: file, line: line)
    }

    /// Returns once the given behavior settings are stored and applied.
    func waitForSettings(_ settings: ServerConfigBuilder, in countly: CountlyInstance,
                         file: StaticString = #filePath, line: UInt = #line) {
        let expected = settings.document()["c"] as? NSDictionary
        waitUntil("the behavior settings to be stored", file: file, line: line) {
            core(of: countly).keyValueStore.serverConfig?["c"] as? NSDictionary == expected
        }
        settle()
    }
}
