import CoreLocation
import Countly
import Foundation
import ObjectiveC
import SQLite3
import XCTest

/// How much work each SDK scenario does: how often it writes to storage, how many bytes those writes put there, and the
/// requests it queues and sends. The counts are exact, so CI compares them with the base branch and checks that every
/// round gives the same counts.
///
/// Every Countly SDK runs the same scenarios, one per public feature. Those that only record and queue run offline, as
/// in every SDK's request records: nothing is delivered, so their counts are what the calls cost to record and queue
/// (parity, views, crash, consent, device-id, events, user-profile, location, attribution, push, direct-request). Those
/// that fetch from the server run online, every request answered as a server would (`ServerAnswers`): start,
/// remote-config, feedback, content, and queue_drain, which sends what was queued offline. Each call settles before the
/// next one is made, so the counts never depend on timing. The SDK has no performance monitoring, so there is no apm
/// scenario.
///
/// Storage is the request queue's SQLite database and the SDK's keys in `UserDefaults`. A write is a committed database
/// transaction or one `UserDefaults` change; its bytes are those of the queue rows it writes or of the value it stores.
/// Requests queued are the new rows of the queue, their bytes those of each request as it is queued; requests sent are
/// those the server answered. Bytes are those of the text, percent-encoding undone and each run of digits, hexadecimal
/// address, UUID or generated event or view ID counted as one byte, so timestamps, durations and memory addresses do not
/// move them. Each scenario prints one `COUNTLY_WORK {json}` line.
final class WorkCountBenchmarks: XCTestCase {
    override func setUp() {
        XCTAssertTrue(Bench.uiKitLoaded)
        LocalNetwork.isOffline = false
        Bench.reset()
        WorkCounter.shared.installStorageHooks()
        LocalNetwork.onRequest = { WorkCounter.shared.countSent($0) }
    }

    override func tearDown() {
        LocalNetwork.onRequest = nil
        LocalNetwork.isOffline = false
        LocalNetwork.isHolding = false
        WorkCounter.shared.detachDatabase()
        Bench.reset()
    }

    /// A session with an event of every segmentation value type and a full user profile.
    func testParity() {
        let countly = startQuietly(offline: true)
        step { countly.sessions.beginSession() }
        step {
            countly.events.recordEvent("purchase", segmentation: WorkCountBenchmarks.paritySegmentation(), count: 2, sum: 9.99, duration: 5)
        }
        step {
            countly.userProfile.setProperties([
                "name": "John Doe", "username": "john_d", "email": "john@example.com", "organization": "Countly",
                "phone": "1234567890", "picture": "https://example.com/picture.jpg", "gender": "M", "byear": 1980,
                "tier": "gold", "age": 30,
            ])
            countly.userProfile.save()
        }
        // a session update reports elapsed seconds, so at least one has to pass for it to be sent
        Bench.settle(1.1)
        step { countly.sessions.updateSession() }
        countly.sessions.endSession()
        report("parity")
    }

    /// A session with two views, the first one stopped.
    func testViews() {
        let countly = startQuietly(offline: true)
        step { countly.sessions.beginSession() }
        step { _ = countly.views.startView("Home", segmentation: ["source": "scenario"]) }
        step { countly.views.stopView(name: "Home") }
        step { _ = countly.views.startView("Settings") }
        countly.sessions.endSession()
        report("views")
    }

    /// A breadcrumb and a handled exception with segmentation.
    func testCrash() {
        let countly = startQuietly(offline: true)
        step { countly.crashes.addCrashBreadcrumb("breadcrumb one") }
        let exception = NSException(name: NSExceptionName("ParityCrash"), reason: "parity crash", userInfo: nil)
        countly.crashes.recordException(exception, isFatal: false, segmentation: ["tier": "gold"])
        report("crash")
    }

    /// Consent given for sessions and events, then taken back for events.
    func testConsent() {
        let countly = startQuietly(offline: true) { $0.requiresConsent = true }
        step { countly.consent.giveConsent(for: [.sessions, .events]) }
        step { countly.sessions.beginSession() }
        step { countly.events.recordEvent("consented") }
        step { countly.consent.cancelConsent(for: .events) }
        step { countly.events.recordEvent("not_consented") }
        countly.sessions.endSession()
        report("consent")
    }

    /// The device ID changed with a merge, then without one.
    func testDeviceID() {
        let countly = startQuietly(offline: true)
        step { countly.sessions.beginSession() }
        step { countly.deviceID.changeWithMerge("parity-device-002") }
        step { countly.events.recordEvent("after_merge") }
        step { countly.deviceID.changeWithoutMerge("parity-device-003") }
        step { countly.events.recordEvent("after_new_id") }
        countly.sessions.endSession()
        report("device-id")
    }

    /// start(with:) on an empty store.
    func testStart() {
        WorkCounter.shared.reset()
        Countly.shared.start(with: WorkCountBenchmarks.config())
        WorkCounter.shared.attachDatabase(countingStoredRows: true)
        report("start")
    }

    /// 100 requests queued while the first of them waits for its answer, then sent: every request sent is removed from
    /// the stored queue. The SDK holds a failed request back for a second or more, so the requests are queued behind
    /// one that is not answered yet rather than while offline.
    func testQueueDrain() {
        let countly = startQuietly()
        LocalNetwork.isHolding = true
        for request in 0..<100 {
            countly.addDirectRequest(["benchmark": "queued", "index": "\(request)"])
        }
        XCTAssertTrue(Bench.wait { Bench.queuedRequests.count == 100 && LocalNetwork.pendingCount == 1 }, "the requests were not queued")
        WorkCounter.shared.waitForWrites()
        WorkCounter.shared.reset()
        LocalNetwork.isHolding = false
        report("queue_drain")
    }

    /// A plain event, a timed event ended with segmentation, and a timed event cancelled, in a session.
    func testEvents() {
        let countly = startQuietly(offline: true)
        step { countly.sessions.beginSession() }
        step { countly.events.recordEvent("plain", segmentation: ["tier": "gold"], count: 1, sum: 2.5) }
        step { countly.events.startEvent("timed") }
        step { countly.events.endEvent("timed", segmentation: ["step": "checkout"], count: 1, sum: 0) }
        step { countly.events.startEvent("cancelled") }
        step { countly.events.cancelEvent("cancelled") }
        countly.sessions.endSession()
        report("events")
    }

    /// Every kind of user profile change, saved once.
    func testUserProfile() {
        let countly = startQuietly(offline: true)
        step {
            let profile = countly.userProfile
            profile.setProperties(["name": "Jane Doe", "email": "jane@example.com", "tier": "gold"])
            profile.setProperty("plan", value: "pro")
            profile.setOnce("first_seen", value: "today")
            profile.increment("visits")
            profile.incrementBy("points", value: 10)
            profile.multiply("score", value: 2)
            profile.max("best", value: 99)
            profile.min("worst", value: 1)
            profile.push("tags", value: "new")
            profile.pushUnique("badges", value: "early")
            profile.pull("tags", value: "old")
            profile.save()
        }
        report("user-profile")
    }

    /// A location with a city, a country and an IP address, then location turned off.
    func testLocation() {
        let countly = startQuietly(offline: true)
        step {
            countly.location.recordLocation(CLLocationCoordinate2D(latitude: 41.0082, longitude: 28.9784), city: "Istanbul", isoCountryCode: "TR", ipAddress: "10.0.0.1")
        }
        step { countly.location.disableLocationInfo() }
        report("location")
    }

    /// Every remote config key downloaded, one key read with enrollment, then the A/B tests of two keys entered and left.
    func testRemoteConfig() {
        let countly = startQuietly()
        var downloaded = false
        step { countly.remoteConfig.downloadKeys { _, _, _, _ in downloaded = true } }
        XCTAssertTrue(downloaded, "the remote config download never completed")
        step { _ = countly.remoteConfig.getValueAndEnroll("benchmark_key") }
        step { countly.remoteConfig.enrollIntoABTests(forKeys: ["benchmark_key", "benchmark_flag"]) }
        step { countly.remoteConfig.exitABTests(forKeys: ["benchmark_key", "benchmark_flag"]) }
        report("remote-config")
    }

    /// The feedback widget list fetched, a result recorded for its NPS widget and a rating widget result recorded, then
    /// both sent.
    func testFeedback() {
        let countly = startQuietly()
        var widgets: [CountlyFeedbackWidget] = []
        step { countly.feedback.getAvailableFeedbackWidgets { list, _ in widgets = list ?? [] } }
        XCTAssertEqual(widgets.count, 3)
        step { widgets.first { $0.type == .nps }?.recordResult(["rating": 9, "comment": "fine"]) }
        step { countly.feedback.recordRatingWidget(id: "benchmark-rating", rating: 4, comment: "fine", userCanBeContacted: false) }
        step { countly.requestQueue.attemptToSendStoredRequests() }
        report("feedback")
    }

    /// The content zone entered until its content is fetched, which shows nothing, then exited.
    func testContent() {
        let countly = startQuietly()
        // the SDK fetches content only once 4 seconds have passed since it started
        Bench.settle(4.5)
        quiesce()
        WorkCounter.shared.reset()
        let fetched = LocalNetwork.answered("content")
        countly.content.enterContentZone()
        XCTAssertTrue(Bench.wait { LocalNetwork.answered("content") > fetched }, "the content was never fetched")
        quiesce()
        step { countly.content.exitContentZone() }
        report("content")
    }

    /// A direct attribution of a Countly campaign and an indirect one with an advertising ID.
    func testAttribution() {
        let countly = startQuietly(offline: true)
        step { countly.attribution.recordDirectAttribution(campaignType: "countly", campaignData: #"{"cid":"parity-campaign","cly_uid":"parity-user"}"#) }
        step { countly.attribution.recordIndirectAttribution(["idfa": "00000000-0000-0000-0000-000000000001"]) }
        report("attribution")
    }

    /// A push token handed to the SDK and sent, then an action recorded on a notification.
    func testPush() {
        let countly = startQuietly(offline: true) { $0.sendPushTokenAlways = true }
        step {
            Countly.didRegisterForRemoteNotifications(deviceToken: Data(repeating: 0xab, count: 32))
            countly.push.recordPushNotificationToken()
        }
        step { countly.push.recordAction(for: ["c": ["i": "parity-notification"]], clickedButtonIndex: 1) }
        report("push")
    }

    /// Two requests added to the queue directly.
    func testDirectRequest() {
        let countly = startQuietly(offline: true)
        step { countly.addDirectRequest(["campaign": "spring", "source": "parity"]) }
        step { countly.addDirectRequest(["campaign": "summer", "source": "parity"]) }
        report("direct-request")
    }

    /// The configuration of the request scenarios: their app key, host and device ID, with `Bench.config()`'s network.
    private static func config(_ adjust: (CountlyConfig) -> Void = { _ in }) -> CountlyConfig {
        let config = Bench.config()
        config.appKey = "parity-app-key"
        config.host = "https://parity.example"
        config.deviceID = "parity-device-001"
        adjust(config)
        return config
    }

    /// The event segmentation of the parity scenario, with one value of every type.
    private static func paritySegmentation() -> [String: Any] {
        let maxInt = 2147483647
        return [
            "nar": "uto", "sasuke": maxInt, "sakura": false, "itachi": Double.greatestFiniteMagnitude,
            "kakaski": Double.leastNonzeroMagnitude, "hashirama": -maxInt, "tobi": ["obito": "uchiha", "zetsu": "white"],
            "stringList": ["value1", "value2", "value3"], "intList": [1, 2, 3], "doubleList": [1.1, 2.2, 3.3],
            "boolList": [true, false, true], "mixedList": ["value1", 2, 3.3, true] as [Any],
            "mapList": [["key1": "value1", "key2": 2], ["key1": "value2", "key2": 3], ["key1": "value3", "key2": 4]] as [[String: Any]],
        ]
    }

    /// Makes one scenario call, then waits until the SDK has finished what it started.
    private func step(_ call: () -> Void) {
        call()
        quiesce()
    }

    /// Starts the SDK with the scenario configuration, offline or online, waits until its start has settled, and
    /// counts from there.
    @discardableResult
    private func startQuietly(offline: Bool = false, _ adjust: (CountlyConfig) -> Void = { _ in }) -> CountlyInstance {
        LocalNetwork.isOffline = offline
        Countly.shared.start(with: WorkCountBenchmarks.config(adjust))
        WorkCounter.shared.attachDatabase()
        quiesce()
        WorkCounter.shared.reset()
        return Countly.shared
    }

    /// Waits until every request is answered and nothing has moved for a quarter of a second.
    private func quiesce(timeout: TimeInterval = 30) {
        let deadline = Date().addingTimeInterval(timeout)
        var last = WorkCounter.shared.state()
        var stableSince = Date()
        while Date() < deadline {
            Bench.settle(0.02)
            let now = WorkCounter.shared.state()
            if now != last || !now.idle {
                last = now
                stableSince = Date()
            } else if Date().timeIntervalSince(stableSince) >= 0.25 {
                return
            }
        }
        XCTFail("the SDK was still busy after \(timeout) seconds: \(last)")
    }

    /// Waits for the scenario's work to finish and prints its counts.
    private func report(_ scenario: String) {
        quiesce()
        var fields = WorkCounter.shared.counts()
        fields["scenario"] = scenario
        Bench.emit("COUNTLY_WORK", fields)
    }
}

/// Counts the SDK's storage writes and requests. `UserDefaults` changes are counted through hooks on `UserDefaults`, and
/// the request queue's rows through SQLite's update and statement hooks on the queue's connection; the text of each row
/// written is read on a connection of the benchmarks' own once its transaction is committed. The queue commits its
/// changes in batches whose size depends on timing, so rows, not transactions, are what is counted.
final class WorkCounter {
    static let shared = WorkCounter()

    /// What `quiesce` watches: requests under way, and totals that move while the SDK is busy.
    struct State: Equatable {
        var unansweredRequests: Int
        var storageWrites: Int
        var requestsSent: Int
        var queueLength: Int

        /// Whether no request is under way.
        var idle: Bool { unansweredRequests == 0 }
    }

    /// The prefix of every key the SDK stores in `UserDefaults`.
    private static let keyPrefix = "kCountly"
    /// The statement the queue empties its table with, which deletes without calling the update hook.
    private static let emptyQueue = "DELETE FROM requests"
    /// The number of log frames past which SQLite checkpoints a database by default, which the log hook takes over.
    private static let autoCheckpointFrames: Int32 = 1000

    private let lock = NSLock()
    private var storageWrites = 0
    private var storageBytes = 0
    private var requestsQueued = 0
    private var requestsSent = 0
    private var requestBytes = 0
    private var newestRow: Int64 = 0
    private var writtenRows: [(sequence: Int64, isNew: Bool)] = []
    private var unreadRows = 0
    private var reader: OpaquePointer?
    private var writeQueue: DispatchQueue?
    private var hooksInstalled = false

    /// Puts the `UserDefaults` hooks in place, once for the process; they count only the SDK's keys.
    func installStorageHooks() {
        guard !lock.withLock({ hooksInstalled }) else { return }
        lock.withLock { hooksInstalled = true }

        typealias SetObject = @convention(c) (AnyObject, Selector, AnyObject?, NSString) -> Void
        typealias RemoveObject = @convention(c) (AnyObject, Selector, NSString) -> Void

        hook(UserDefaults.self, "setObject:forKey:") { (original: SetObject, selector) in
            { (this: AnyObject, value: AnyObject?, key: NSString) in
                original(this, selector, value, key)
                self.countDefaultsWrite(key as String, value)
            } as @convention(block) (AnyObject, AnyObject?, NSString) -> Void
        }
        hook(UserDefaults.self, "removeObjectForKey:") { (original: RemoveObject, selector) in
            { (this: AnyObject, key: NSString) in
                original(this, selector, key)
                self.countDefaultsWrite(key as String, nil)
            } as @convention(block) (AnyObject, NSString) -> Void
        }
    }

    /// Puts the hooks on the default instance's request queue connection, which the SDK opens in start(with:). They are
    /// set on the queue's write queue, the only one that uses the connection, because SQLite stops a process that uses
    /// one connection from two threads at once. With `countingStoredRows`, the rows already stored count as written and
    /// queued, for a scenario that starts the SDK itself.
    func attachDatabase(countingStoredRows: Bool = false) {
        guard let queue = SDKInternals.requestQueueWriteQueue() else {
            XCTFail("the SDK has no request queue")
            return
        }
        queue.sync {
            guard let connection = SDKInternals.requestQueueConnection(), let path = sqlite3_db_filename(connection, "main") else {
                XCTFail("the SDK has no request queue database open")
                return
            }
            var opened: OpaquePointer?
            guard sqlite3_open_v2(path, &opened, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let opened else {
                sqlite3_close_v2(opened)
                XCTFail("the request queue database cannot be read")
                return
            }
            let stored = WorkCounter.rows(in: opened, "SELECT seq, body FROM requests")
            lock.withLock {
                reader = opened
                writeQueue = queue
                newestRow = Swift.max(newestRow, stored.map(\.sequence).max() ?? 0)
                if countingStoredRows {
                    for row in stored {
                        let bytes = WorkCounter.normalizedBytes(row.body)
                        storageWrites += 1
                        storageBytes += bytes
                        requestsQueued += 1
                        requestBytes += bytes
                    }
                }
            }
            let context = Unmanaged.passUnretained(self).toOpaque()
            sqlite3_update_hook(connection, { context, operation, _, table, row in
                guard let table, String(cString: table) == "requests" else { return }
                let counter = Unmanaged<WorkCounter>.fromOpaque(context!).takeUnretainedValue()
                if operation == SQLITE_INSERT {
                    counter.rowWritten(row)
                } else if operation == SQLITE_DELETE {
                    counter.rowsDeleted(1)
                }
            }, context)
            sqlite3_trace_v2(connection, UInt32(SQLITE_TRACE_STMT), { _, context, statement, _ in
                guard let sql = sqlite3_sql(OpaquePointer(statement)), String(cString: sql) == WorkCounter.emptyQueue else { return 0 }
                let counter = Unmanaged<WorkCounter>.fromOpaque(context!).takeUnretainedValue()
                counter.rowsDeleted(counter.committedRowCount())
                return 0
            }, context)
            sqlite3_wal_hook(connection, { context, connection, database, frames in
                Unmanaged<WorkCounter>.fromOpaque(context!).takeUnretainedValue().readWrittenRows()
                if frames >= WorkCounter.autoCheckpointFrames {
                    sqlite3_wal_checkpoint_v2(connection, database, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
                }
                return SQLITE_OK
            }, context)
        }
    }

    /// Takes the hooks off the request queue connection, on its write queue, and closes the benchmarks' own connection.
    func detachDatabase() {
        let queue = lock.withLock { writeQueue }
        queue?.sync {
            if let connection = SDKInternals.requestQueueConnection() {
                sqlite3_update_hook(connection, nil, nil)
                sqlite3_trace_v2(connection, 0, nil, nil)
                sqlite3_wal_autocheckpoint(connection, WorkCounter.autoCheckpointFrames)
            }
        }
        let opened = lock.withLock { () -> OpaquePointer? in
            defer {
                reader = nil
                writeQueue = nil
                newestRow = 0
                writtenRows = []
            }
            return reader
        }
        sqlite3_close_v2(opened)
    }

    /// Waits until the request queue has written every change made so far, so the rows a request came from are written
    /// before the request is answered and removed, whatever the timing.
    func waitForWrites() {
        lock.withLock { writeQueue }?.sync {}
    }

    /// Replaces one instance method with the block `make` builds from the original implementation.
    private func hook<Original>(_ type: AnyClass, _ name: String, _ make: (Original, Selector) -> Any) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type, selector) else {
            fatalError("\(type) has no method \(name)")
        }
        let original = method_getImplementation(method)
        let block = make(unsafeBitCast(original, to: Original.self), selector)
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    /// Counts one change to an SDK key in `UserDefaults` and the bytes of the value it stores.
    private func countDefaultsWrite(_ key: String, _ value: AnyObject?) {
        guard key.hasPrefix(WorkCounter.keyPrefix) else { return }
        let bytes = WorkCounter.storedBytes(value)
        lock.withLock {
            storageWrites += 1
            storageBytes += bytes
        }
    }

    /// Notes a queue row a statement wrote, a new request when its sequence is past every one seen so far.
    private func rowWritten(_ sequence: Int64) {
        lock.withLock {
            let isNew = sequence > newestRow
            if isNew {
                newestRow = sequence
                requestsQueued += 1
            }
            storageWrites += 1
            writtenRows.append((sequence, isNew))
        }
    }

    /// Counts queue rows a statement deleted.
    private func rowsDeleted(_ count: Int) {
        lock.withLock { storageWrites += count }
    }

    /// The rows of the queue's last committed state, on the write queue.
    private func committedRowCount() -> Int {
        guard let connection = lock.withLock({ reader }) else { return 0 }
        return WorkCounter.rows(in: connection, "SELECT seq, body FROM requests").count
    }

    /// Reads the text of the rows the transaction just committed wrote, on the write queue, before a later
    /// transaction can delete them.
    private func readWrittenRows() {
        let (rows, connection) = lock.withLock { () -> ([(sequence: Int64, isNew: Bool)], OpaquePointer?) in
            defer { writtenRows = [] }
            return (writtenRows, reader)
        }
        guard let connection, !rows.isEmpty else { return }
        let stored = Dictionary(WorkCounter.rows(in: connection, "SELECT seq, body FROM requests").map { ($0.sequence, $0.body) }) { first, _ in first }
        for row in rows {
            guard let body = stored[row.sequence] else {
                lock.withLock { unreadRows += 1 }
                continue
            }
            let bytes = WorkCounter.normalizedBytes(body)
            lock.withLock {
                storageBytes += bytes
                if row.isNew {
                    requestBytes += bytes
                }
            }
        }
    }

    /// The sequence and text of every row a query on a connection returns.
    private static func rows(in connection: OpaquePointer, _ sql: String) -> [(sequence: Int64, body: String)] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        var rows: [(sequence: Int64, body: String)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let body = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            rows.append((sqlite3_column_int64(statement, 0), body))
        }
        return rows
    }

    /// Counts one request the server answered with a success, once the queue has written what it had to.
    func countSent(_ request: URLRequest) {
        waitForWrites()
        lock.withLock { requestsSent += 1 }
    }

    /// Starts counting from zero; the queue rows written so far stay counted as queued already.
    func reset() {
        lock.withLock {
            storageWrites = 0
            storageBytes = 0
            requestsQueued = 0
            requestsSent = 0
            requestBytes = 0
            unreadRows = 0
        }
    }

    /// The totals so far, in the result line's field names.
    func counts() -> [String: Any] {
        lock.withLock {
            if unreadRows > 0 {
                XCTFail("\(unreadRows) queue rows were deleted before their text could be read")
            }
            return ["storage_writes": storageWrites, "storage_bytes": storageBytes, "requests_queued": requestsQueued,
                    "requests_sent": requestsSent, "request_bytes": requestBytes]
        }
    }

    /// What is under way and what has moved, for `quiesce`.
    func state() -> State {
        let queueLength = Bench.queuedRequests.count
        return lock.withLock {
            State(unansweredRequests: LocalNetwork.pendingCount, storageWrites: storageWrites, requestsSent: requestsSent,
                  queueLength: queueLength)
        }
    }

    /// The bytes a value stored in `UserDefaults` takes as text: its normalized bytes for text, each text of a list of
    /// them, another list or a dictionary, and its length for data.
    private static func storedBytes(_ value: AnyObject?) -> Int {
        switch value {
        case nil:
            return 0
        case let data as Data:
            return data.count
        case let text as String:
            return normalizedBytes(text)
        case let texts as [String]:
            return texts.reduce(0) { $0 + normalizedBytes($1) }
        case let list as [Any] where JSONSerialization.isValidJSONObject(list):
            return normalizedBytes(String(decoding: try! JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]), as: UTF8.self))
        case let map as [String: Any] where JSONSerialization.isValidJSONObject(map):
            return normalizedBytes(String(decoding: try! JSONSerialization.data(withJSONObject: map, options: [.sortedKeys]), as: UTF8.self))
        default:
            return normalizedBytes(String(describing: value!))
        }
    }

    /// Hexadecimal addresses, UUIDs and the IDs the SDK generates for events and views (eight base64 characters, a `/`
    /// escaped in JSON, and a timestamp), which change from run to run.
    private static let volatile = try! NSRegularExpression(pattern: #"0x[0-9A-Fa-f]+|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|(?:[A-Za-z0-9+]|\\?/){8}[0-9]{13}"#)

    /// The bytes of request text with percent-encoding undone and each run of digits, address, UUID or generated ID
    /// counted as one byte.
    static func normalizedBytes(_ text: String) -> Int {
        let decoded = text.removingPercentEncoding ?? text
        let stable = volatile.stringByReplacingMatches(in: decoded, range: NSRange(decoded.startIndex..., in: decoded), withTemplate: "#")
        var count = 0
        var inDigits = false
        for byte in stable.utf8 {
            let digit = byte >= 0x30 && byte <= 0x39
            if !(digit && inDigits) {
                count += 1
            }
            inDigits = digit
        }
        return count
    }
}
