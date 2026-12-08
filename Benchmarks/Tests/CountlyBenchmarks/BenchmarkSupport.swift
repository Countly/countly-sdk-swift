import Countly
import Darwin
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Answers every request the SDK sends at once, with what a server answers (`ServerAnswers`), or with a lost connection
/// while `isOffline` is set, so no measurement waits on a network; while `isHolding` is set, a request waits for its
/// answer until it is turned off. The work counts read each request it delivers through `onRequest`.
final class LocalNetwork: URLProtocol {
    private static let lock = NSLock()
    private static var offline = false
    private static var holding = false
    private static var unanswered = 0
    private static var answeredKinds: [String: Int] = [:]
    private static var observer: ((URLRequest) -> Void)?

    /// Called with each request it answers with a success, before answering.
    static var onRequest: ((URLRequest) -> Void)? {
        get { lock.withLock { observer } }
        set { lock.withLock { observer = newValue } }
    }

    /// Whether requests fail as if the device had no connection.
    static var isOffline: Bool {
        get { lock.withLock { offline } }
        set { lock.withLock { offline = newValue } }
    }

    /// Whether requests wait unanswered, as on a slow connection, until this is turned off.
    static var isHolding: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }

    /// Requests started and not answered yet.
    static var pendingCount: Int {
        lock.withLock { unanswered }
    }

    /// How many requests of a kind (`ServerAnswers.kind(of:)`) were answered with a success so far.
    static func answered(_ kind: String) -> Int {
        lock.withLock { answeredKinds[kind, default: 0] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        LocalNetwork.lock.withLock { LocalNetwork.unanswered += 1 }
        while LocalNetwork.isHolding {
            usleep(1000)
        }
        if LocalNetwork.isOffline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        } else {
            LocalNetwork.onRequest?(request)
            let kind = ServerAnswers.kind(of: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: ServerAnswers.body(forKind: kind))
            client?.urlProtocolDidFinishLoading(self)
            LocalNetwork.lock.withLock { LocalNetwork.answeredKinds[kind, default: 0] += 1 }
        }
        LocalNetwork.lock.withLock { LocalNetwork.unanswered -= 1 }
    }

    override func stopLoading() {}
}

/// Reads the CPU's own counters: the instructions the calling thread retired, and those the whole process retired.
///
/// Both functions are looked up at run time; where the kernel does not count instructions, as on some virtual
/// machines, they answer nil and only the clock is reported.
enum Counters {
    private typealias ThreadSelfCounts = @convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32
    private typealias ProcPidRusage = @convention(c) (Int32, Int32, UnsafeMutableRawPointer) -> Int32
    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let threadSelfCounts = dlsym(rtldDefault, "thread_selfcounts").map { unsafeBitCast($0, to: ThreadSelfCounts.self) }
    private static let procPidRusage = dlsym(rtldDefault, "proc_pid_rusage").map { unsafeBitCast($0, to: ProcPidRusage.self) }

    /// Instructions retired so far by the calling thread, or nil where the kernel does not count them.
    static func threadInstructions() -> UInt64? {
        guard let threadSelfCounts else { return nil }
        var counts: (UInt64, UInt64) = (0, 0)
        // 1 asks for instructions and cycles, in that order
        let status = withUnsafeMutableBytes(of: &counts) { threadSelfCounts(1, $0.baseAddress!, 16) }
        return status == 0 && counts.0 > 0 ? counts.0 : nil
    }

    /// Instructions retired so far by every thread of this process, or nil where the kernel does not count them.
    static func processInstructions() -> UInt64? {
        guard let procPidRusage else { return nil }
        var info = rusage_info_v4()
        let status = withUnsafeMutableBytes(of: &info) { procPidRusage(getpid(), RUSAGE_INFO_V4, $0.baseAddress!) }
        return status == 0 && info.ri_instructions > 0 ? info.ri_instructions : nil
    }
}

/// Counts the memory allocations one thread makes, through the allocator's logging hook (`malloc_logger`), which works
/// the same on any Mac, virtual machines included. Counting is on only between `start()` and `stop()`, because the hook
/// runs on every allocation of the process.
enum Allocations {
    private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    private static let hook = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")?.assumingMemoryBound(to: Logger?.self)
    private static let counter: UnsafeMutablePointer<UInt64> = {
        let pointer = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
        pointer.initialize(to: 0)
        return pointer
    }()
    private static var counted = pthread_self()
    // 2 is MALLOC_LOG_TYPE_ALLOCATE: malloc, calloc and the new block of a realloc
    private static let logger: Logger = { type, _, _, _, _, _ in
        if type & 2 != 0 && pthread_equal(pthread_self(), Allocations.counted) != 0 {
            Allocations.counter.pointee += 1
        }
    }

    /// Whether a sanitizer's runtime is loaded: it brings its own allocator, which the hook must not be set beside.
    private static let sanitized: Bool = {
        let runtimes: [String] = ["__tsan_init", "__asan_init"]
        return runtimes.contains { dlsym(UnsafeMutableRawPointer(bitPattern: -2), $0) != nil }
    }()

    /// Starts counting the calling thread's allocations; false where the hook is missing or already in use, or a
    /// sanitizer runs.
    static func start() -> Bool {
        guard !sanitized, let hook, hook.pointee == nil else { return false }
        counted = pthread_self()
        counter.pointee = 0
        hook.pointee = logger
        return true
    }

    /// Stops counting and answers how many allocations the thread made since `start()`.
    static func stop() -> UInt64 {
        hook?.pointee = nil
        return counter.pointee
    }
}

/// What the benchmarks share: the SDK configuration, waiting, and the result lines.
enum Bench {
    /// A production-like configuration: logging off, manual sessions, every request answered by `LocalNetwork`.
    static func config() -> CountlyConfig {
        let config = CountlyConfig()
        config.appKey = "benchmark-app-key"
        config.host = "https://benchmark.invalid"
        config.deviceID = "benchmark-device"
        config.manualSessionHandling = true
        config.enableOrientationTracking = false
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [LocalNetwork.self]
        config.urlSessionConfiguration = session
        return config
    }

    /// Asks UIKit for the device's interface idiom once, which in a test process with no app loads the app's
    /// initialization context over a system connection that can take seconds; an app has it loaded before it starts
    /// the SDK, so the benchmarks load it before they measure.
    static let uiKitLoaded: Bool = {
        #if canImport(UIKit) && !os(watchOS)
        _ = UIDevice.current.userInterfaceIdiom
        #endif
        return true
    }()

    /// Stops the default instance and deletes everything it stored, so the next start begins from an empty store.
    static func reset() {
        Countly.shared.halt(clearStorage: true)
    }

    /// Runs the main run loop for the given time, so the work the SDK queued goes on.
    static func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// Runs the main run loop until `done` answers true, so completions the SDK calls on the main queue can run, or
    /// until `timeout` passes; answers whether `done` came true.
    @discardableResult
    static func wait(timeout: TimeInterval = 30, until done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() >= deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.001))
        }
        return true
    }

    /// The requests waiting in the default instance's queue.
    static var queuedRequests: [String] {
        Countly.shared.requestQueue.queuedRequests()
    }

    /// Prints one result line, `<tag> {json}` with sorted keys, for the CI scripts to collect.
    static func emit(_ tag: String, _ fields: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        print("\(tag) \(String(decoding: data, as: UTF8.self))")
        fflush(stdout)
    }
}

/// Reads state the SDK keeps private, through reflection, for what the public API does not show: its request queue's
/// database connection and its session update timer. Each lookup goes by type names, not property names, and stops the
/// test when the SDK no longer has what it looks for, so a change inside the SDK fails loudly here.
enum SDKInternals {
    /// The SQLite connection of the default instance's request queue, or nil while it has none open.
    static func requestQueueConnection() -> OpaquePointer? {
        let path = ["SDKCore", "RequestQueueStore", "RequestQueueDatabase", "SQLiteConnection"]
        guard let connection = follow(path, from: Countly.shared) else { return nil }
        return property("handle", of: connection) as? OpaquePointer
    }

    /// The queue that runs every write of the default instance's request queue, or nil while it has no queue.
    static func requestQueueWriteQueue() -> DispatchQueue? {
        guard let store = follow(["SDKCore", "RequestQueueStore"], from: Countly.shared) else { return nil }
        return property("writeQueue", of: store) as? DispatchQueue
    }

    /// The default instance's session update timer, or nil while it runs none.
    static func sessionUpdateTimer() -> Timer? {
        guard let sessions = follow(["SDKCore", "ModuleRegistry", "SessionsModule"], from: Countly.shared) else { return nil }
        return property("updateTimer", of: sessions) as? Timer
    }

    /// Walks from `root` to the stored property of each type in `path` in turn, Optionals unwrapped; nil when one of
    /// them holds nothing, and a failure when the SDK has no such property.
    private static func follow(_ path: [String], from root: Any) -> Any? {
        var current: Any = root
        for wanted in path {
            guard let child = Mirror(reflecting: current).children.first(where: { typeName(of: $0.value) == wanted }) else {
                fatalError("\(type(of: current)) holds no \(wanted); the benchmarks need updating for the SDK")
            }
            guard let value = unwrapped(child.value) else { return nil }
            current = value
        }
        return current
    }

    /// The stored property `label` of `subject`, unwrapped; a failure when the SDK has no such property.
    private static func property(_ label: String, of subject: Any) -> Any? {
        guard let child = Mirror(reflecting: subject).children.first(where: { $0.label == label }) else {
            fatalError("\(type(of: subject)) has no \(label); the benchmarks need updating for the SDK")
        }
        return unwrapped(child.value)
    }

    /// The type name of a value, an Optional's wrapped type for an Optional.
    private static func typeName(of value: Any) -> String {
        let name = String(describing: type(of: value))
        if name.hasPrefix("Optional<") && name.hasSuffix(">") {
            return String(name.dropFirst("Optional<".count).dropLast())
        }
        return name
    }

    /// The value an Optional holds, nil for an empty one, and any other value as it is.
    private static func unwrapped(_ value: Any) -> Any? {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        return mirror.children.first.flatMap { unwrapped($0.value) }
    }
}
