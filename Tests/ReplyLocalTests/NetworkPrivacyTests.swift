import Foundation
import ReplyLocalCore

/// Intercepts every URL request the system tries to make so tests can assert that
/// on-device generation produces zero network egress (NFR-2).
final class NetworkTrap: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var count = 0
    private static let lock = NSLock()

    static func reset() { lock.lock(); count = 0; lock.unlock() }
    static func requestCount() -> Int { lock.lock(); defer { lock.unlock() }; return count }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.lock(); count += 1; lock.unlock()
        return true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

func runNetworkPrivacyTests() {
    URLProtocol.registerClass(NetworkTrap.self)
    defer { URLProtocol.unregisterClass(NetworkTrap.self) }

    // Control: prove the trap actually intercepts outbound requests.
    NetworkTrap.reset()
    let semaphore = DispatchSemaphore(value: 0)
    let task = URLSession.shared.dataTask(with: URL(string: "http://example.invalid/ping")!) { _, _, _ in
        semaphore.signal()
    }
    task.resume()
    _ = semaphore.wait(timeout: .now() + 5)
    T.group("network trap intercepts outbound requests (control)") {
        T.expect(NetworkTrap.requestCount() >= 1, "trap should observe the control request")
    }

    // NFR-2: a full on-device draft generation must make no network requests.
    NetworkTrap.reset()
    let generator = MockReplyGenerator(tokenDelayNanos: 0)
    let request = DraftRequest(context: ManualContext.fromPasted("Are we still on for dinner tonight?"),
                               tone: .warm, count: 3)
    let result = T.awaitResult { @Sendable in
        do { return .success(try await generator.generateDrafts(request)) }
        catch { return .failure(error) }
    }
    T.group("NFR-2: on-device generation makes zero network requests") {
        if case .success(let drafts) = result {
            T.expect(drafts.count == 3, "expected drafts to be produced offline")
        } else {
            T.expect(false, "generation failed")
        }
        T.eq(NetworkTrap.requestCount(), 0)
    }
}
