import Foundation

/// What a Countly server answers each SDK request with, in the shapes the SDK reads, so every feature that fetches
/// something gets an answer it can use. The benchmarks and the launch app answer through it, and every Countly SDK's
/// benchmarks answer the same.
enum ServerAnswers {
    /// The kind of request, from its path and its `method` parameter: content, feedback, remote config, server config,
    /// or other.
    static func kind(of request: URLRequest) -> String {
        if request.url?.path.hasSuffix("/o/sdk/content") == true {
            return "content"
        }
        switch method(of: request) {
        case "feedback": return "feedback"
        case "rc": return "rc"
        case "sc": return "sc"
        default: return "other"
        }
    }

    /// The body the server answers a request of `kind` (`kind(of:)`) with, with status 200.
    static func body(forKind kind: String) -> Data {
        let json: String
        switch kind {
        case "content":
            json = #"{"html":"","geo":{}}"#
        case "feedback":
            json = #"{"result":[{"_id":"benchmark-nps","type":"nps","name":"NPS","tg":[]},"#
                + #"{"_id":"benchmark-survey","type":"survey","name":"Survey","tg":[]},"#
                + #"{"_id":"benchmark-rating","type":"rating","name":"Rating","tg":[]}]}"#
        case "rc":
            json = #"{"benchmark_key":"value","benchmark_flag":true}"#
        case "sc":
            json = "{}"
        default:
            json = #"{"result":"Success"}"#
        }
        return Data(json.utf8)
    }

    /// The request's `method` parameter, from its URL or, for a POST, from its body, which a request reaches a
    /// `URLProtocol` with as a stream.
    private static func method(of request: URLRequest) -> String? {
        let query = request.url?.query ?? body(of: request)
        var components = URLComponents()
        components.percentEncodedQuery = query
        return components.queryItems?.first { $0.name == "method" }?.value
    }

    /// The text of a request's body, read from its stream when it has one.
    private static func body(of request: URLRequest) -> String? {
        if let data = request.httpBody {
            return String(decoding: data, as: UTF8.self)
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
