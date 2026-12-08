import CoreLocation
import Countly
import Darwin
import XCTest

/// What public SDK calls cost the app thread that makes them and the whole process, called as an app calls them.
///
/// Each benchmark runs its body `BENCH_ITERATIONS` times (10 by default; CI drops the first as warm-up) and prints one
/// `COUNTLY_BENCH {json}` line per iteration, per call: the calling thread's wall time and instructions across the body,
/// and the whole process's instructions across the body plus a short settle, so work the SDK hands to its queues is
/// counted too. The benchmark names are the ones every Countly SDK uses; the SDK has no performance monitoring, so the
/// apm benchmarks are left out.
final class CallCostBenchmarks: XCTestCase {
    private let iterations = Int(ProcessInfo.processInfo.environment["BENCH_ITERATIONS"] ?? "") ?? 10
    private let fullQueue = 1000
    /// How long each iteration waits after its body: long enough for the work the SDK queued to count in the process's
    /// instructions where the machine counts them, and only for that work to finish where it does not.
    private let settleAfterBody: TimeInterval = Counters.processInstructions() == nil ? 0.1 : 0.3

    override func setUp() {
        XCTAssertTrue(Bench.uiKitLoaded)
        LocalNetwork.isOffline = false
        LocalNetwork.isHolding = false
        Bench.reset()
    }

    override func tearDown() {
        LocalNetwork.isOffline = false
        LocalNetwork.isHolding = false
        Bench.reset()
    }

    /// Runs `body`, which makes `calls` calls, once per iteration between `prepare` and `cleanup`, both untimed, and
    /// prints what one call cost. Then runs it once more counting the calling thread's allocations, apart from the
    /// timed iterations because the counting hook slows every allocation. `callingThread` is false for a body that
    /// waits, whose own thread's instructions and allocations would only measure the wait.
    private func bench(_ name: String, calls: Int, callingThread: Bool = true, prepare: () -> Void = {}, cleanup: () -> Void = {}, body: () -> Void) {
        for iteration in 0..<iterations {
            prepare()
            Bench.settle(0.05)
            let process0 = Counters.processInstructions()
            let clock0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let thread0 = Counters.threadInstructions()
            body()
            let thread1 = Counters.threadInstructions()
            let clock1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            Bench.settle(settleAfterBody)
            let process1 = Counters.processInstructions()
            cleanup()
            let perCall = { (total: UInt64) in Double(total) / Double(calls) }
            var fields: [String: Any] = ["bench": name, "iteration": iteration, "time_ns": perCall(clock1 - clock0)]
            if callingThread, let thread0, let thread1 { fields["instructions"] = perCall(thread1 - thread0) }
            if let process0, let process1 { fields["all_thread_instructions"] = perCall(process1 - process0) }
            Bench.emit("COUNTLY_BENCH", fields)
        }
        guard callingThread else { return }
        prepare()
        Bench.settle(0.05)
        let counting = Allocations.start()
        body()
        let allocations = Allocations.stop()
        Bench.settle(settleAfterBody)
        cleanup()
        if counting {
            Bench.emit("COUNTLY_BENCH", ["bench": name, "iteration": iterations, "allocations": Double(allocations) / Double(calls)])
        }
    }

    /// Starts the default instance with `Bench.config()`, changed by `adjust`, and lets its start settle.
    @discardableResult
    private func start(_ adjust: (CountlyConfig) -> Void = { _ in }) -> CountlyInstance {
        let config = Bench.config()
        adjust(config)
        Countly.shared.start(with: config)
        Bench.settle(0.3)
        return Countly.shared
    }

    /// Queues `count` requests while offline, so they wait in the queue.
    private func queueWhileOffline(_ count: Int) {
        LocalNetwork.isOffline = true
        for request in 0..<count {
            Countly.shared.addDirectRequest(["benchmark": "queued", "index": "\(request)"])
        }
        Bench.settle(0.2)
    }

    /// start(with:) on an empty store: what the SDK adds to the app's launch.
    func testInit() {
        bench("init", calls: 1, prepare: { Bench.reset() }) {
            Countly.shared.start(with: Bench.config())
        }
    }

    /// start(with:) with 1000 requests stored by an earlier run that was offline; they stay offline while measured.
    func testInitWithFullQueue() {
        bench("initWithFullQueue", calls: 1, prepare: {
            Bench.reset()
            start()
            queueWhileOffline(fullQueue)
            Countly.shared.halt()
        }, cleanup: { LocalNetwork.isOffline = false }) {
            Countly.shared.start(with: Bench.config())
        }
    }

    /// 500 events with three segmentation keys, sent to the request queue five times on the default threshold of 100.
    func testRecordEvent() {
        let countly = start()
        let segmentation = ["plan": "gold", "screen": "home", "variant": "b"]
        bench("recordEvent", calls: 500, cleanup: { countly.requestQueue.flushQueues() }) {
            for _ in 0..<500 {
                countly.events.recordEvent("benchmark_event", segmentation: segmentation, count: 1, sum: 0)
            }
        }
    }

    /// 100 views started and stopped, the calls each screen change makes.
    func testStartAndStopView() {
        let countly = start()
        bench("startAndStopView", calls: 100, cleanup: { countly.requestQueue.flushQueues() }) {
            for _ in 0..<100 {
                if let id = countly.views.startView("BenchmarkScreen") {
                    countly.views.stopView(id: id)
                }
            }
        }
    }

    /// 100 requests added to a queue that already holds the 1000 the SDK keeps at most, while offline.
    func testAddRequestToFullQueue() {
        let countly = start()
        queueWhileOffline(fullQueue)
        bench("addRequestToFullQueue", calls: 100) {
            for request in 0..<100 {
                countly.addDirectRequest(["benchmark": "added", "index": "\(request)"])
            }
        }
    }

    /// One tick of the SDK's session update timer with 10 events waiting to be sent.
    func testTimerTick() {
        let countly = start()
        guard let timer = SDKInternals.sessionUpdateTimer() else {
            XCTFail("the SDK runs no session update timer")
            return
        }
        bench("timerTick", calls: 1, prepare: {
            for _ in 0..<10 {
                countly.events.recordEvent("benchmark_event")
            }
        }) {
            timer.fire()
        }
    }

    /// 50 user profile saves with custom properties, each of which queues a request.
    func testUserProfileSave() {
        let countly = start()
        bench("userProfileSave", calls: 50, cleanup: { countly.requestQueue.flushQueues() }) {
            for visit in 0..<50 {
                countly.userProfile.setProperties(["tier": "gold", "visits": visit])
                countly.userProfile.save()
            }
        }
    }

    /// 100 requests queued behind one that waits for its answer, then sent: each one sent is removed from the stored
    /// queue. The SDK holds a failed request back for a second or more, so they are not queued while offline.
    func testQueueDrain() {
        let countly = start()
        bench("queueDrain", calls: 100, callingThread: false, prepare: {
            LocalNetwork.isHolding = true
            for request in 0..<100 {
                countly.addDirectRequest(["benchmark": "queued", "index": "\(request)"])
            }
            XCTAssertTrue(Bench.wait { Bench.queuedRequests.count == 100 && LocalNetwork.pendingCount == 1 }, "the requests were not queued")
        }, cleanup: { countly.requestQueue.flushQueues() }) {
            LocalNetwork.isHolding = false
            XCTAssertTrue(Bench.wait { Bench.queuedRequests.isEmpty }, "the queue was not sent")
        }
    }

    /// 20 manual sessions begun, updated and ended.
    func testSessionBeginUpdateEnd() {
        let countly = start()
        bench("sessionBeginUpdateEnd", calls: 20) {
            for _ in 0..<20 {
                countly.sessions.beginSession()
                countly.sessions.updateSession()
                countly.sessions.endSession()
            }
        }
    }

    /// 20 device ID changes with a merge, each to a new ID.
    func testDeviceIdChangeWithMerge() {
        let countly = start()
        var change = 0
        bench("deviceIdChangeWithMerge", calls: 20) {
            for _ in 0..<20 {
                change += 1
                countly.deviceID.changeWithMerge("benchmark-merged-\(change)")
            }
        }
    }

    /// 20 device ID changes without a merge, each to a new ID.
    func testDeviceIdChangeWithoutMerge() {
        let countly = start()
        var change = 0
        bench("deviceIdChangeWithoutMerge", calls: 20) {
            for _ in 0..<20 {
                change += 1
                countly.deviceID.changeWithoutMerge("benchmark-new-\(change)")
            }
        }
    }

    /// Consent given for every feature at once, from none.
    func testConsentGiveAll() {
        let countly = start { $0.requiresConsent = true }
        bench("consentGiveAll", calls: 1, prepare: { countly.consent.cancelAllConsents() }) {
            countly.consent.giveAllConsents()
        }
    }

    /// Consent taken back for every feature at once, from all.
    func testConsentRemoveAll() {
        let countly = start { $0.requiresConsent = true }
        bench("consentRemoveAll", calls: 1, prepare: { countly.consent.giveAllConsents() }) {
            countly.consent.cancelAllConsents()
        }
    }

    /// 100 timed events started and ended with segmentation.
    func testRecordEventTimed() {
        let countly = start()
        let segmentation = ["plan": "gold", "screen": "home"]
        bench("recordEventTimed", calls: 100, cleanup: { countly.requestQueue.flushQueues() }) {
            for _ in 0..<100 {
                countly.events.startEvent("benchmark_timed")
                countly.events.endEvent("benchmark_timed", segmentation: segmentation, count: 1, sum: 0)
            }
        }
    }

    /// 20 handled exceptions recorded with segmentation, each with the stack trace and binary images the SDK collects.
    func testCrashRecordHandled() {
        let countly = start()
        let exception = NSException(name: NSExceptionName("BenchmarkException"), reason: "benchmark", userInfo: nil)
        bench("crashRecordHandled", calls: 20) {
            for _ in 0..<20 {
                countly.crashes.recordException(exception, isFatal: false, segmentation: ["tier": "gold"])
            }
        }
    }

    /// 100 crash breadcrumbs.
    func testCrashAddBreadcrumb() {
        let countly = start()
        bench("crashAddBreadcrumb", calls: 100) {
            for crumb in 0..<100 {
                countly.crashes.addCrashBreadcrumb("benchmark breadcrumb \(crumb)")
            }
        }
    }

    /// 50 locations recorded with a city, a country and an IP address.
    func testLocationSet() {
        let countly = start()
        let location = CLLocationCoordinate2D(latitude: 41.0082, longitude: 28.9784)
        bench("locationSet", calls: 50) {
            for _ in 0..<50 {
                countly.location.recordLocation(location, city: "Istanbul", isoCountryCode: "TR", ipAddress: "10.0.0.1")
            }
        }
    }

    /// One download of every remote config key, until its completion runs.
    func testRemoteConfigDownload() {
        let countly = start()
        bench("remoteConfigDownload", calls: 1, callingThread: false) {
            var done = false
            countly.remoteConfig.downloadKeys { _, _, _, _ in done = true }
            XCTAssertTrue(Bench.wait { done }, "the remote config download never completed")
        }
    }

    /// 500 reads of every remote config value, after a download.
    func testRemoteConfigGetValues() {
        let countly = start()
        var done = false
        countly.remoteConfig.downloadKeys { _, _, _, _ in done = true }
        XCTAssertTrue(Bench.wait { done }, "the remote config download never completed")
        bench("remoteConfigGetValues", calls: 500) {
            for _ in 0..<500 {
                _ = countly.remoteConfig.getAllValues()
            }
        }
    }

    /// One fetch of the feedback widget list, until its completion runs.
    func testFeedbackGetWidgets() {
        let countly = start()
        bench("feedbackGetWidgets", calls: 1, callingThread: false) {
            var widgets = 0
            var done = false
            countly.feedback.getAvailableFeedbackWidgets { list, _ in
                widgets = list?.count ?? 0
                done = true
            }
            XCTAssertTrue(Bench.wait { done }, "the feedback widget list never arrived")
            XCTAssertEqual(widgets, 3)
        }
    }

    /// 50 rating widget results recorded.
    func testRatingRecord() {
        let countly = start()
        bench("ratingRecord", calls: 50, cleanup: { countly.requestQueue.flushQueues() }) {
            for _ in 0..<50 {
                countly.feedback.recordRatingWidget(id: "benchmark-rating", rating: 4, comment: "fine", userCanBeContacted: false)
            }
        }
    }

    /// The content zone entered until its content is fetched, which shows nothing, then exited.
    func testContentEnterZone() {
        let countly = start()
        // the SDK fetches content only once 4 seconds have passed since it started
        Bench.settle(4.5)
        bench("contentEnterZone", calls: 1, callingThread: false) {
            let fetched = LocalNetwork.answered("content")
            countly.content.enterContentZone()
            XCTAssertTrue(Bench.wait { LocalNetwork.answered("content") > fetched }, "the content was never fetched")
            countly.content.exitContentZone()
        }
    }

    /// 20 direct attributions of a Countly campaign.
    func testAttributionDirect() {
        let countly = start()
        bench("attributionDirect", calls: 20) {
            for _ in 0..<20 {
                countly.attribution.recordDirectAttribution(campaignType: "countly", campaignData: #"{"cid":"benchmark-campaign","cly_uid":"benchmark-user"}"#)
            }
        }
    }

    /// 20 indirect attributions with an advertising ID.
    func testAttributionIndirect() {
        let countly = start()
        bench("attributionIndirect", calls: 20) {
            for _ in 0..<20 {
                countly.attribution.recordIndirectAttribution(["idfa": "00000000-0000-0000-0000-000000000001"])
            }
        }
    }

    /// 20 push tokens handed to the SDK and sent, as after each registration.
    func testPushToken() {
        let countly = start { $0.sendPushTokenAlways = true }
        var registration = 0
        bench("pushToken", calls: 20) {
            for _ in 0..<20 {
                registration += 1
                Countly.didRegisterForRemoteNotifications(deviceToken: withUnsafeBytes(of: registration.bigEndian) { Data($0) + Data(count: 24) })
                countly.push.recordPushNotificationToken()
            }
        }
    }

    /// 50 push notification actions recorded.
    func testPushAction() {
        let countly = start()
        let notification: [AnyHashable: Any] = ["c": ["i": "benchmark-notification"]]
        bench("pushAction", calls: 50, cleanup: { countly.requestQueue.flushQueues() }) {
            for button in 0..<50 {
                countly.push.recordAction(for: notification, clickedButtonIndex: button % 3)
            }
        }
    }

    /// 100 requests added to the queue directly.
    func testDirectRequest() {
        let countly = start()
        bench("directRequest", calls: 100, cleanup: { countly.requestQueue.flushQueues() }) {
            for request in 0..<100 {
                countly.addDirectRequest(["benchmark": "direct", "index": "\(request)"])
            }
        }
    }
}
