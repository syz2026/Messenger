import Foundation
import ReplyLocalCore

/// A `URLProtocol` that answers any request with a 200 response and then trickles
/// data forever (never completes) until `stopLoading()` is called — simulating an
/// in-flight download that only ends via cancellation. Registered on the *session's*
/// `URLSessionConfiguration.protocolClasses`, not the global `URLProtocol.registerClass`
/// registry, because download tasks do not reliably honor the global registry.
final class SlowDownloadProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var _didStartLoading = false
    nonisolated(unsafe) private static var _didObserveStopLoading = false
    nonisolated(unsafe) private static var _startedLoadingSemaphore = DispatchSemaphore(value: 0)
    private static let lock = NSLock()

    /// Resets observed flags AND the start-loading semaphore, so a fresh
    /// `waitForStartLoading` in the next scenario can't be satisfied by a
    /// signal left over from a previous one.
    static func reset() {
        lock.lock()
        _didStartLoading = false
        _didObserveStopLoading = false
        _startedLoadingSemaphore = DispatchSemaphore(value: 0)
        lock.unlock()
    }
    static var didStartLoading: Bool {
        lock.lock(); defer { lock.unlock() }; return _didStartLoading
    }
    static var didObserveStopLoading: Bool {
        lock.lock(); defer { lock.unlock() }; return _didObserveStopLoading
    }

    /// Blocks until `startLoading()` has actually been called (a real signal
    /// from the protocol), rather than polling with `Thread.sleep`. `timeout`
    /// is a bounded failure guard — if streaming never starts, this returns
    /// `false` instead of hanging the suite — not the primary synchronization
    /// mechanism, which is the semaphore signalled by `startLoading()` itself.
    static func waitForStartLoading(timeout: TimeInterval) -> Bool {
        let sem: DispatchSemaphore = { lock.lock(); defer { lock.unlock() }; return _startedLoadingSemaphore }()
        return sem.wait(timeout: .now() + timeout) == .success
    }

    private var timer: DispatchSourceTimer?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let sem: DispatchSemaphore = {
            Self.lock.lock()
            defer { Self.lock.unlock() }
            Self._didStartLoading = true
            return Self._startedLoadingSemaphore
        }()
        sem.signal()
        guard let url = request.url else { return }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "100000000"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        let queue = DispatchQueue(label: "slow-download-protocol")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.02, repeating: 0.02)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didLoad: Data(repeating: 0x41, count: 4096))
        }
        self.timer = timer
        timer.resume()
    }

    override func stopLoading() {
        Self.lock.lock(); Self._didObserveStopLoading = true; Self.lock.unlock()
        timer?.cancel()
        timer = nil
    }
}

/// Swift 6 forbids calling `DispatchSemaphore.wait()` directly from an `async`
/// function body; routing through a plain synchronous function is the
/// standard workaround for a deliberate, short-lived test rendezvous block.
private func blockingWait(_ semaphore: DispatchSemaphore) {
    semaphore.wait()
}

/// Runs `downloader.download(...)` in an unstructured `Task` and waits (bounded)
/// for it to settle, returning what it threw (if anything). Shared by every
/// cancellation scenario below so each only has to describe its own setup.
private func awaitDownload(_ task: Task<Void, Error>, timeout: TimeInterval) -> (finished: Bool, caught: Error?) {
    final class ResultBox: @unchecked Sendable {
        var caught: Error?
        var finished = false
    }
    let box = ResultBox()
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do {
            try await task.value
        } catch {
            box.caught = error
        }
        box.finished = true
        semaphore.signal()
    }
    let promptlyFinished = semaphore.wait(timeout: .now() + timeout) == .success
    return (promptlyFinished && box.finished, box.caught)
}

func runResumableDownloaderCancellationTests() {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ReplyLocalResumableDownloader-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    func makeDownloader() -> ResumableDownloader {
        let config = URLSessionConfiguration.default
        config.protocolClasses = [SlowDownloadProtocol.self]
        return ResumableDownloader(configuration: config)
    }

    // MARK: In-flight cancellation (defect B) + double-cancel idempotence

    SlowDownloadProtocol.reset()
    let inFlightDestination = tmpDir.appendingPathComponent("in-flight.bin")
    let inFlightURL = URL(string: "https://example.invalid/slow-weights.bin")!
    let inFlightDownloader = makeDownloader()
    let inFlightTask: Task<Void, Error> = Task {
        try await inFlightDownloader.download(from: inFlightURL, to: inFlightDestination, resumeDataURL: nil) { _, _ in }
    }

    // Block on the protocol's own start-loading signal (not a sleep/poll) so
    // the test deterministically exercises an in-flight cancellation.
    let startedInTime = SlowDownloadProtocol.waitForStartLoading(timeout: 5)

    // Double-cancel/idempotence: cancelling the same Task twice must not
    // cause a second continuation resume. `CheckedContinuation` traps the
    // whole process on a genuine double-resume, so simply reaching the
    // assertions below (rather than crashing) is itself part of the evidence.
    inFlightTask.cancel()
    inFlightTask.cancel()

    let inFlightResult = awaitDownload(inFlightTask, timeout: 5)

    T.group("ResumableDownloader: Swift Task cancellation stops an in-flight download (defect B)") {
        T.expect(startedInTime, "protocol should have signalled startLoading() before cancellation")
        T.expect(inFlightResult.finished, "cancelling the Task should make download(...) return promptly, not hang")
        // ResumableDownloader itself surfaces URLSession's own cancellation error
        // (delivered through the delegate's didCompleteWithError) rather than a
        // Swift CancellationError; HuggingFaceModelDownloader.mapCancellation is
        // what converts that to CancellationError for callers (tested below).
        let urlError = inFlightResult.caught as? URLError
        T.expect(urlError?.code == .cancelled,
                 "cancelling the Swift Task should surface URLError.cancelled from the delegate error path, got \(String(describing: inFlightResult.caught))")
        T.expect(SlowDownloadProtocol.didObserveStopLoading,
                 "the URLProtocol should observe stopLoading() when the underlying URLSessionTask is cancelled")
    }

    // MARK: Deterministic pre-start cancellation

    // A `Task { ... }.cancel()` called right after creation is only
    // *probabilistically* pre-start — Swift's cooperative thread pool could in
    // principle start running the child concurrently before the next line
    // executes. A semaphore rendezvous makes this actually deterministic: the
    // child blocks until the parent has already cancelled it and only then
    // proceeds, so `Task.isCancelled` is guaranteed true before `download(...)`
    // ever runs its first cancellation check — exercising ResumableDownloader's
    // "already cancelled" branch, which must skip `task.resume()` entirely.
    SlowDownloadProtocol.reset()
    let preStartDestination = tmpDir.appendingPathComponent("pre-start.bin")
    let preStartURL = URL(string: "https://example.invalid/pre-start-cancel.bin")!
    let preStartDownloader = makeDownloader()
    let readyToStart = DispatchSemaphore(value: 0)
    let preStartTask: Task<Void, Error> = Task {
        blockingWait(readyToStart)
        try await preStartDownloader.download(from: preStartURL, to: preStartDestination, resumeDataURL: nil) { _, _ in }
    }
    preStartTask.cancel()
    readyToStart.signal()

    let preStartResult = awaitDownload(preStartTask, timeout: 5)

    T.group("ResumableDownloader: cancellation before the task ever starts skips resume() (defect B, pre-start)") {
        T.expect(preStartResult.finished, "a pre-cancelled download should resolve promptly, not hang")
        T.expect(!SlowDownloadProtocol.didStartLoading,
                 "a download cancelled before it starts must never reach URLProtocol.startLoading()")
        T.expect(preStartResult.caught != nil, "a pre-cancelled download should throw, not succeed")
        if let error = preStartResult.caught {
            let isCancellationShaped = (error is CancellationError) || ((error as? URLError)?.code == .cancelled)
            T.expect(isCancellationShaped, "expected a cancellation-shaped error, got \(error)")
        }
    }

    T.group("HuggingFaceModelDownloader.mapCancellation: maps cancellation shapes, passes through others (defect B)") {
        T.expect(HuggingFaceModelDownloader.mapCancellation(CancellationError()) is CancellationError,
                 "an existing CancellationError should pass through unchanged")
        T.expect(HuggingFaceModelDownloader.mapCancellation(URLError(.cancelled)) is CancellationError,
                 "URLError.cancelled should map to CancellationError")
        let notCancelled = URLError(.notConnectedToInternet)
        T.expect((HuggingFaceModelDownloader.mapCancellation(notCancelled) as? URLError)?.code == .notConnectedToInternet,
                 "a non-cancellation URLError should be returned unchanged")
        let other = ModelDownloadError.checksumMismatch("f")
        if case .checksumMismatch = HuggingFaceModelDownloader.mapCancellation(other) as? ModelDownloadError {
            T.expect(true)
        } else {
            T.expect(false, "a non-cancellation error should be returned unchanged")
        }
    }

    // Hardening: a plain NSError shaped like NSURLErrorDomain/NSURLErrorCancelled
    // — as opposed to a genuine `URLError` value — must still map to
    // CancellationError. This is the shape some Foundation/ObjC-originated call
    // paths (and some cross-boundary error rethrows) actually deliver, and it's
    // easy for `error as? URLError` alone to miss depending on how the error
    // was boxed. Exercises the raw NSError domain/code fallback directly.
    T.group("HuggingFaceModelDownloader.mapCancellation: hardened against NSError-shaped NSURLErrorDomain/.cancelled") {
        let rawNSError = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled,
                                  userInfo: [NSLocalizedDescriptionKey: "cancelled"])
        T.expect(HuggingFaceModelDownloader.mapCancellation(rawNSError) is CancellationError,
                 "a raw NSError with NSURLErrorDomain/NSURLErrorCancelled should map to CancellationError")

        let rawNSErrorOtherCode = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        T.expect(!(HuggingFaceModelDownloader.mapCancellation(rawNSErrorOtherCode) is CancellationError),
                 "a raw NSError with a non-cancelled NSURLErrorDomain code must NOT map to CancellationError")

        let unrelatedDomainError = NSError(domain: "com.example.other", code: -999)
        T.expect(!(HuggingFaceModelDownloader.mapCancellation(unrelatedDomainError) is CancellationError),
                 "code -999 in an unrelated domain must NOT be treated as cancellation")
    }
}
