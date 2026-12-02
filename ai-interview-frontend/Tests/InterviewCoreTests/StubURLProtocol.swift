import Foundation

/// Serves canned HTTP responses to a URLSession, keyed by path, for provider tests.
final class StubURLProtocol: URLProtocol {
    struct Response {
        var status: Int
        var body: Data
        var headers: [String: String] = ["content-type": "application/json"]

        static func json(_ status: Int, _ body: String) -> Response { Response(status: status, body: Data(body.utf8)) }
        static func sse(_ lines: [String]) -> Response {
            Response(status: 200, body: Data((lines.joined(separator: "\n\n") + "\n\n").utf8), headers: ["content-type": "text/event-stream"])
        }
    }

    /// Per-test routes: "METHOD path" → response, or an error to simulate network failures.
    nonisolated(unsafe) static var routes: [String: Result<Response, URLError>] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    static func session(_ routes: [String: Result<Response, URLError>]) -> URLSession {
        lock.lock(); self.routes = routes; requests = []; lock.unlock()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func recordedRequests() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            recorded.httpBody = data
        }
        let key = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
        Self.lock.lock()
        Self.requests.append(recorded)
        let route = Self.routes[key]
        Self.lock.unlock()

        switch route {
        case .success(let response)?:
            let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: response.body)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error)?:
            client?.urlProtocol(self, didFailWithError: error)
        case nil:
            let http = HTTPURLResponse(url: request.url!, statusCode: 599, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{\"error\":{\"message\":\"no stub for \(key)\"}}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
