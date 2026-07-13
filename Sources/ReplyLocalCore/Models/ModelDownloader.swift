import Foundation
import CryptoKit

public struct RemoteFile: Sendable, Equatable {
    public let name: String
    public let url: URL
    public let size: Int64?
    /// SHA-256 hex (available for LFS weight files), used for integrity (FR-2).
    public let sha256: String?

    public init(name: String, url: URL, size: Int64?, sha256: String?) {
        self.name = name
        self.url = url
        self.size = size
        self.sha256 = sha256
    }
}

public enum ModelDownloadError: Error, LocalizedError {
    case listingFailed(String)
    case checksumMismatch(String)
    case insufficientDiskSpace(neededBytes: Int64, availableBytes: Int64)
    case cancelled
    case underlying(Error)

    public var errorDescription: String? {
        switch self {
        case .listingFailed(let repo): return "Couldn't list model files for \(repo)."
        case .checksumMismatch(let file): return "Checksum mismatch for \(file); it will be re-downloaded."
        case .insufficientDiskSpace(let needed, let available):
            let need = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
            let free = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
            return "Not enough free space — this needs about \(need) plus a little room (\(free) free). Free up space and try again."
        case .cancelled: return "The download was cancelled."
        case .underlying(let error): return error.localizedDescription
        }
    }
}

/// Streaming SHA-256 of files and data (FR-2 integrity verification).
public enum ChecksumVerifier {
    public static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public protocol ModelDownloading: Sendable {
    func remoteFiles(for tier: ModelTier) async throws -> [RemoteFile]
    func download(_ files: [RemoteFile],
                  to directory: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws
}

package struct ProgressThrottle: Sendable {
    private var lastForwarded: Double?
    private var didForwardTerminal = false

    package init() {}

    package mutating func shouldForward(_ fraction: Double) -> Bool {
        let clamped = min(max(fraction, 0.0), 1.0)
        if lastForwarded == nil {
            lastForwarded = clamped
            if clamped >= 1.0 { didForwardTerminal = true }
            return true
        }
        if clamped >= 1.0 {
            guard !didForwardTerminal else { return false }
            didForwardTerminal = true
            lastForwarded = 1.0
            return true
        }
        if let lastForwarded, (clamped - lastForwarded) >= 0.005 {
            self.lastForwarded = clamped
            return true
        }
        return false
    }
}

/// Downloads MLX-format Gemma weights directly over HTTPS from Hugging Face — no
/// Hugging Face SDK dependency, so it works in the default (no-MLX) build too.
/// Supports cross-launch resume (URLSession resume data) and per-file checksums.
public struct HuggingFaceModelDownloader: ModelDownloading {
    public init() {}

    /// Maps cooperative Swift Task cancellation and its URLSession expression
    /// (`URLError.cancelled` / `NSURLErrorCancelled`) to `CancellationError`, so
    /// callers can use `catch is CancellationError` to distinguish user/task
    /// cancellation from a real download failure (defect B). Any other error is
    /// returned unchanged. `package`-visible so this pure mapping is directly
    /// unit-testable without a network round-trip.
    ///
    /// Checks both the typed `URLError` shape and the raw `NSError`
    /// domain/code as a hardened fallback: Swift normally bridges any
    /// `NSError` with domain `NSURLErrorDomain` to `URLError` automatically,
    /// but that bridging is implicit machinery this function doesn't control
    /// (it can vary by Foundation/platform, or be defeated if an error is
    /// re-boxed across a boundary in a way that loses the bridge). The
    /// explicit `NSError` check makes the intent self-documenting and doesn't
    /// depend on that machinery holding.
    package static func mapCancellation(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return CancellationError()
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return CancellationError()
        }
        return error
    }

    private struct HFTreeEntry: Decodable {
        let type: String
        let path: String
        let size: Int64?
        let lfs: HFLFS?
    }
    private struct HFLFS: Decodable {
        let oid: String?
        let size: Int64?
    }

    public func remoteFiles(for tier: ModelTier) async throws -> [RemoteFile] {
        let repo = tier.huggingFaceRepo
        guard let api = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true") else {
            throw ModelDownloadError.listingFailed(repo)
        }
        let (data, response) = try await URLSession.shared.data(from: api)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ModelDownloadError.listingFailed(repo)
        }
        let entries = try JSONDecoder().decode([HFTreeEntry].self, from: data)
        return entries.filter { $0.type == "file" }.compactMap { entry in
            guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(entry.path)") else {
                return nil
            }
            return RemoteFile(name: entry.path,
                              url: url,
                              size: entry.lfs?.size ?? entry.size,
                              sha256: entry.lfs?.oid)
        }
    }

    public func download(_ files: [RemoteFile],
                         to directory: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        let totalBytes = max(files.reduce(0) { $0 + ($1.size ?? 0) }, 1)
        var completedBytes: Int64 = 0
        let progressForwarder = LockedProgressForwarder(progress: progress)

        // Fail early (rather than mid-download) if the volume can't hold the
        // files still missing, plus headroom to write/verify them (FR-1).
        let missingBytes = files.reduce(Int64(0)) { sum, file in
            let destination = directory.appendingPathComponent(file.name)
            let onDisk = fileSize(at: destination)
            return sum + max((file.size ?? 0) - onDisk, 0)
        }
        if missingBytes > 0,
           let free = Self.availableDiskBytes(at: directory),
           free < missingBytes + 500_000_000 {
            throw ModelDownloadError.insufficientDiskSpace(neededBytes: missingBytes, availableBytes: free)
        }

        for file in files {
            if Task.isCancelled { throw ModelDownloadError.cancelled }
            let destination = directory.appendingPathComponent(file.name)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

            // File-level resume: skip a file that's already present and (if known) verified.
            if let size = file.size, fileSize(at: destination) == size {
                if let sha = file.sha256 {
                    if (try? ChecksumVerifier.sha256(of: destination)) == sha {
                        completedBytes += size
                        progressForwarder.forward(min(Double(completedBytes) / Double(totalBytes), 1.0))
                        continue
                    }
                } else {
                    completedBytes += size
                    progressForwarder.forward(min(Double(completedBytes) / Double(totalBytes), 1.0))
                    continue
                }
            }

            let downloader = ResumableDownloader()
            let resumeURL = directory.appendingPathComponent(file.name + ".resume")
            let baseCompleted = completedBytes
            do {
                try await downloader.download(from: file.url, to: destination, resumeDataURL: resumeURL) { written, _ in
                    let fraction = Double(baseCompleted + written) / Double(totalBytes)
                    progressForwarder.forward(min(fraction, 1.0))
                }
            } catch {
                let mapped = Self.mapCancellation(error)
                if mapped is CancellationError {
                    throw mapped
                }
                throw ModelDownloadError.underlying(mapped)
            }

            if let sha = file.sha256 {
                let actual = try ChecksumVerifier.sha256(of: destination)
                guard actual == sha else {
                    try? FileManager.default.removeItem(at: destination)
                    throw ModelDownloadError.checksumMismatch(file.name)
                }
            }
            completedBytes += file.size ?? fileSize(at: destination)
            progressForwarder.forward(min(Double(completedBytes) / Double(totalBytes), 1.0))
        }
        progressForwarder.forward(1.0)
    }

    private func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    /// Free space available for important on-disk resources on the destination volume.
    private static func availableDiskBytes(at directory: URL) -> Int64? {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

private final class LockedProgressForwarder: @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var throttle = ProgressThrottle()

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func forward(_ fraction: Double) {
        let clamped = min(max(fraction, 0.0), 1.0)
        let shouldForward: Bool = {
            lock.lock()
            defer { lock.unlock() }
            return throttle.shouldForward(clamped)
        }()
        if shouldForward {
            progress(clamped)
        }
    }
}

/// URLSession download with cross-launch resume support via persisted resume data.
///
/// `package`-visible (rather than `internal`) so the test target — a sibling
/// target in this package, without `@testable` import support — can inject a
/// test `URLSessionConfiguration` and exercise cancellation network-free.
package final class ResumableDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// Everything mutable is grouped so every access — including the initial
    /// writes in `download(...)` — goes through `lock`. `destination`/
    /// `resumeDataURL`/`progressHandler` are single-use-per-instance by
    /// design (set once before `task.resume()`), but delegate callbacks land
    /// on a URLSession-owned thread/queue and the cancellation path can race
    /// the delegate error path, so reads take a lock-protected snapshot
    /// rather than relying on that invariant for memory safety too.
    private struct MutableState {
        var continuation: CheckedContinuation<Void, Error>?
        var activeTask: URLSessionDownloadTask?
        var destination: URL?
        var resumeDataURL: URL?
        var progressHandler: (@Sendable (Int64, Int64) -> Void)?
    }

    private var session: URLSession!
    private let lock = NSLock()
    private var state = MutableState()

    package init(configuration: URLSessionConfiguration = .default) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    package func download(from url: URL,
                  to destination: URL,
                  resumeDataURL: URL?,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        setInitialState(destination: destination, resumeDataURL: resumeDataURL, progressHandler: progress)
        // URLSession strongly retains its delegate (self) until invalidated; this
        // instance is single-use per file, so invalidate to avoid leaking it.
        defer { session.finishTasksAndInvalidate() }

        let task: URLSessionDownloadTask
        if let resumeDataURL, let data = try? Data(contentsOf: resumeDataURL), !data.isEmpty {
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: url)
        }

        // Bridges cooperative Swift Task cancellation (defect B) to the underlying
        // URLSessionDownloadTask: nothing else observes `Task.isCancelled` while a
        // file is downloading, so without this handler cancelling the enclosing
        // Task never stops the transfer or resolves the continuation.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let alreadyCancelled: Bool = {
                    lock.lock()
                    defer { lock.unlock() }
                    state.continuation = continuation
                    state.activeTask = task
                    return Task.isCancelled
                }()
                if alreadyCancelled {
                    cancelActiveTask()
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            cancelActiveTask()
        }
    }

    /// Swift 6 forbids calling `NSLock.lock()`/`.unlock()` directly from an
    /// `async` function body (to steer away from priority-inversion-prone
    /// patterns); routing through a plain synchronous method — like every
    /// other lock use in this class already does via an immediately-invoked
    /// synchronous closure — keeps this one lock-protected too.
    private func setInitialState(destination: URL,
                                  resumeDataURL: URL?,
                                  progressHandler: @escaping @Sendable (Int64, Int64) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        state.destination = destination
        state.resumeDataURL = resumeDataURL
        state.progressHandler = progressHandler
    }

    /// Cancels the in-flight task (producing resume data if the transfer had
    /// started) and stops. The continuation is intentionally NOT resumed here —
    /// cancelling the task drives the delegate's `didCompleteWithError`, which is
    /// the single, lock-protected path that resumes it exactly once.
    private func cancelActiveTask() {
        lock.lock()
        let task = state.activeTask
        lock.unlock()
        guard let task else { return }
        task.cancel(byProducingResumeData: { [weak self] data in
            guard let self, let data, !data.isEmpty else { return }
            let resumeDataURL: URL? = {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.state.resumeDataURL
            }()
            guard let resumeDataURL else { return }
            try? data.write(to: resumeDataURL)
        })
    }

    private func resume(returning: Void) {
        lock.lock()
        let cont = state.continuation
        state.continuation = nil
        state.activeTask = nil
        lock.unlock()
        cont?.resume(returning: ())
    }

    private func resume(throwing error: Error) {
        lock.lock()
        let cont = state.continuation
        state.continuation = nil
        state.activeTask = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }

    package func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let (destination, resumeDataURL): (URL?, URL?) = {
            lock.lock()
            defer { lock.unlock() }
            return (state.destination, state.resumeDataURL)
        }()
        guard let destination else { return }
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: location, to: destination)
            if let resumeDataURL { try? fm.removeItem(at: resumeDataURL) }
            resume(returning: ())
        } catch {
            resume(throwing: error)
        }
    }

    package func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let handler: (@Sendable (Int64, Int64) -> Void)? = {
            lock.lock()
            defer { lock.unlock() }
            return state.progressHandler
        }()
        handler?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    /// The single path that resumes the continuation on failure/cancellation —
    /// including cancellation, which URLSession reports here as a
    /// `NSURLErrorCancelled` (`URLError.cancelled`) error, not as a distinct
    /// callback. Persists resume data from the error's userInfo as a fallback in
    /// case the `cancel(byProducingResumeData:)` completion in `cancelActiveTask`
    /// didn't fire before the task fully completed.
    package func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return } // success path handled in didFinishDownloadingTo
        let resumeDataURL: URL? = {
            lock.lock()
            defer { lock.unlock() }
            return state.resumeDataURL
        }()
        if let resumeDataURL,
           let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? resumeData.write(to: resumeDataURL)
        }
        resume(throwing: error)
    }
}
