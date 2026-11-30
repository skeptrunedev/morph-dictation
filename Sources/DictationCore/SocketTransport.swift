import Foundation

public protocol SocketTransport: AnyObject, Sendable {
    var responseStatus: Int? { get }
    func resume()
    func receive() async throws -> URLSessionWebSocketTask.Message
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func ping(_ completion: @escaping @Sendable (Error?) -> Void)
    func close()
    func refusalError() async -> DictationError?
}

/// All normal traffic uses URLSessionWebSocketTask. A failed HTTP upgrade's body
/// is not exposed by URLSessionWebSocketTask on macOS. For refusals only, repeat
/// that same WebSocket upgrade as an HTTP task to recover Morph's exact JSON.
/// This contacts only the same Morph realtime endpoint and never sends audio.
public final class URLSessionSocket: NSObject, SocketTransport, @unchecked Sendable {
    private let request: URLRequest
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    public var responseStatus: Int? { (task.response as? HTTPURLResponse)?.statusCode }
    public init(request: URLRequest) {
        self.request = request
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        task = session.webSocketTask(with: request)
    }
    public func resume() { task.resume() }
    public func receive() async throws -> URLSessionWebSocketTask.Message { try await task.receive() }
    public func send(_ message: URLSessionWebSocketTask.Message) async throws { try await task.send(message) }
    public func ping(_ completion: @escaping @Sendable (Error?) -> Void) { task.sendPing(pongReceiveHandler: completion) }
    public func close() { task.cancel(with: .goingAway, reason: nil); session.invalidateAndCancel() }
    public func refusalError() async -> DictationError? {
        guard let status = responseStatus, status != 101 else { return nil }
        var request = request
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .local("The refused WebSocket request has an invalid URL.", code: "invalid_endpoint")
        }
        components.scheme = "https"
        guard let diagnosticURL = components.url else {
            return .local("The refused WebSocket request has an invalid URL.", code: "invalid_endpoint")
        }
        request.url = diagnosticURL
        request.timeoutInterval = 5
        request.setValue("Upgrade", forHTTPHeaderField: "Connection")
        request.setValue("websocket", forHTTPHeaderField: "Upgrade")
        request.setValue("13", forHTTPHeaderField: "Sec-WebSocket-Version")
        request.setValue(Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString(), forHTTPHeaderField: "Sec-WebSocket-Key")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
        let diagnostic = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { diagnostic.invalidateAndCancel() }
        guard let (data, response) = try? await diagnostic.data(for: request),
              let response = response as? HTTPURLResponse, response.statusCode != 101,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any] else { return nil }
        return DictationError.decode(error)
    }
}
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Never forward a bearer credential to another host.
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler((response as? HTTPURLResponse)?.statusCode == 101 ? .cancel : .allow)
    }
}
