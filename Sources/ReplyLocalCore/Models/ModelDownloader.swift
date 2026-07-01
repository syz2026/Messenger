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
    case cancelled
    case underlying(Error)

    public var errorDescription: String? {
        switch self {
        case .listingFailed(let repo): return "Couldn't list model files for \(repo)."
        case .checksumMismatch(let file): return "Checksum mismatch for \(file); it will be re-downloaded."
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

/// Downloads MLX-format Gemma weights directly over HTTPS from Hugging Face — no
/// Hugging Face SDK dependency, so it works in the default (no-MLX) build too.
/// Supports cross-launch resume (URLSession resume data) and per-file checksums.
public struct HuggingFaceModelDownloader: ModelDownloading {
    public init() {}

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
                        progress(min(Double(completedBytes) / Double(totalBytes), 1.0))
                        continue
                    }
                } else {
                    completedBytes += size
                    progress(min(Double(completedBytes) / Double(totalBytes), 1.0))
                    continue
                }
            }

            let downloader = ResumableDownloader()
            let resumeURL = directory.appendingPathComponent(file.name + ".resume")
            let baseCompleted = completedBytes
            do {
                try await downloader.download(from: file.url, to: destination, resumeDataURL: resumeURL) { written, _ in
                    let fraction = Double(baseCompleted + written) / Double(totalBytes)
                    progress(min(fraction, 1.0))
                }
            } catch {
                throw ModelDownloadError.underlying(error)
            }

            if let sha = file.sha256 {
                let actual = try ChecksumVerifier.sha256(of: destination)
                guard actual == sha else {
                    try? FileManager.default.removeItem(at: destination)
                    throw ModelDownloadError.checksumMismatch(file.name)
                }
            }
            completedBytes += file.size ?? fileSize(at: destination)
            progress(min(Double(completedBytes) / Double(totalBytes), 1.0))
        }
        progress(1.0)
    }

    private func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}

/// URLSession download with cross-launch resume support via persisted resume data.
final class ResumableDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    private var continuation: CheckedContinuation<Void, Error>?
    private var destination: URL?
    private var resumeDataURL: URL?
    private var progressHandler: (@Sendable (Int64, Int64) -> Void)?

    func download(from url: URL,
                  to destination: URL,
                  resumeDataURL: URL?,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        self.destination = destination
        self.resumeDataURL = resumeDataURL
        self.progressHandler = progress
        // URLSession strongly retains its delegate (self) until invalidated; this
        // instance is single-use per file, so invalidate to avoid leaking it.
        defer { session.finishTasksAndInvalidate() }

        let task: URLSessionDownloadTask
        if let resumeDataURL, let data = try? Data(contentsOf: resumeDataURL), !data.isEmpty {
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: url)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
            task.resume()
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let destination else { return }
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: location, to: destination)
            if let resumeDataURL { try? fm.removeItem(at: resumeDataURL) }
            continuation?.resume(returning: ())
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        progressHandler?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return } // success path handled above
        if let resumeDataURL,
           let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? resumeData.write(to: resumeDataURL)
        }
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
