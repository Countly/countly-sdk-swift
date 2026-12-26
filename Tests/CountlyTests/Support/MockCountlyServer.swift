//
//  MockCountlyServer.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// A request the mock server received, with its parameters decoded.
struct ReceivedRequest {
    let path: String
    let parameters: [String: Any]
    let receivedAt = Date()

    /// What the request is about, by the parameter that tells it apart.
    var kind: String { Self.kind(of: parameters, path: path) }

    /// The events of the request, decoded.
    var events: [[String: Any]] { parameters["events"] as? [[String: Any]] ?? [] }

    /// The time the SDK gave the request, in milliseconds.
    var timestamp: Int64 { TestUtils.int64(parameters["timestamp"]) ?? 0 }

    /// The crash report of the request.
    var crash: [String: Any]? { parameters["crash"] as? [String: Any] }

    static func kind(of parameters: [String: Any], path: String = "") -> String {
        if let method = parameters["method"] as? String { return "method=\(method)" }
        let kinds = [
            "hc", "begin_session", "end_session", "session_duration", "events", "user_details", "crash", "consent",
            "old_device_id", "campaign_id", "aid", "sdk_logs", "ct_results", "token_session", "dr", "metrics", "location"
        ]
        return kinds.first { parameters[$0] != nil } ?? path
    }
}

/// A server for `MockURLProtocol` that keeps every request it gets and answers the
/// behavior settings request.
final class MockCountlyServer {

    /// An answer that is kept back until the semaphore is signalled.
    private struct HeldAnswer {
        let json: String
        let release: DispatchSemaphore
    }

    /// The address of this server alone, so that a request which an earlier run sent late
    /// does not count as one of the current run.
    let url = "https://\(UUID().uuidString.lowercased()).invalid"

    private let lock = NSLock()
    private var requests: [ReceivedRequest] = []
    private var heldAnswers: [HeldAnswer] = []
    private var answer = ServerConfigBuilder().responseJSON()
    private var reachable = true

    /// Whether requests succeed. While they fail, the SDK keeps its queued requests.
    var isReachable: Bool {
        get { locked { reachable } }
        set { locked { reachable = newValue } }
    }

    /// Every request received so far, in the order of their arrival.
    var received: [ReceivedRequest] { locked { requests } }

    /// The requests of the request queue, which come one after the other, without
    /// the ones the SDK sends at once.
    var queued: [ReceivedRequest] { received.filter { $0.kind != "hc" && !$0.kind.hasPrefix("method=") } }

    func received(_ kind: String) -> [ReceivedRequest] { received.filter { $0.kind == kind } }

    func forgetReceived() { locked { requests = [] } }

    /// Answers the next behavior settings requests with the given settings.
    func answerSettings(_ settings: ServerConfigBuilder) { locked { answer = settings.responseJSON() } }

    /// Answers the next behavior settings request with the given settings once the
    /// returned semaphore is signalled.
    func holdNextSettingsAnswer(_ settings: ServerConfigBuilder) -> DispatchSemaphore {
        let release = DispatchSemaphore(value: 0)
        locked { heldAnswers.append(HeldAnswer(json: settings.responseJSON(), release: release)) }
        return release
    }

    /// Makes this the server that `MockURLProtocol` asks.
    func install() {
        MockURLProtocol.respond { [self] captured in reply(to: captured) }
    }

    private func reply(to captured: MockURLProtocol.Captured) -> (status: Int, body: Data)? {
        guard !captured.path.hasSuffix("/settle") else { return (200, Data("{}".utf8)) }
        guard isReachable, captured.url.absoluteString.hasPrefix(url) else { return nil }

        let request = ReceivedRequest(path: captured.path, parameters: TestUtils.parseQuery(captured.query))
        locked { requests.append(request) }
        guard request.kind == "method=sc" else { return (200, Data(#"{"result":"Success"}"#.utf8)) }

        let held = locked { heldAnswers.isEmpty ? nil : heldAnswers.removeFirst() }
        if let held { _ = held.release.wait(timeout: .now() + 10) }
        return (200, Data((held?.json ?? locked { answer }).utf8))
    }

    private func locked<Result>(_ work: () -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }
}

/// Runs a block on another thread in the middle of an SDK call, the first time the
/// SDK logs the given text.
final class MidCallInterruption: CountlyLoggerDelegate {
    let finished = DispatchSemaphore(value: 0)
    private let text: String
    private let block: () -> Void
    private let lock = NSLock()
    private var hasRun = false

    init(at text: String, _ block: @escaping () -> Void) {
        self.text = text
        self.block = block
    }

    /// Starts the block and gives it the time to finish, which it can not while the
    /// SDK holds it off until the end of the call.
    func internalLog(_ log: String, level: CountlyLogLevel) {
        guard log.contains(text), claim() else { return }
        run()
    }

    /// Runs the block on a thread of its own and waits a moment for it.
    func run() {
        let ran = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            block()
            ran.signal()
            finished.signal()
        }
        _ = ran.wait(timeout: .now() + 0.3)
    }

    private func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        defer { hasRun = true }
        return !hasRun
    }
}
