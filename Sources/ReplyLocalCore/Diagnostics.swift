import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Lightweight crash/breadcrumb diagnostics written to
/// `~/Library/Logs/ReplyLocal/diagnostics.log`.
///
/// Purpose: if generation still fails, the breadcrumbs show how far execution got
/// (e.g. "model load start" with no following "done" => died during load, which on
/// a memory-constrained Mac indicates an OOM/jetsam SIGKILL that cannot be trapped
/// in-process). An in-process crash (SIGSEGV/SIGABRT/uncaught exception) is logged
/// explicitly before the process dies.
public enum Diagnostics {
    nonisolated(unsafe) private static var crashFD: Int32 = -1
    nonisolated(unsafe) private static var installed = false
    private static let maxLogBytes: Int64 = 2 * 1024 * 1024
    private static let writeQueueSpecificKey = DispatchSpecificKey<UInt8>()
    /// Serializes breadcrumb writes so concurrent generate()/MainActor logs don't
    /// interleave or race on the file handle.
    private static let writeQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "ReplyLocal.Diagnostics")
        queue.setSpecific(key: writeQueueSpecificKey, value: 1)
        return queue
    }()
    nonisolated(unsafe) private static var logDirectoryOverrideStorage: URL?

    /// Package-only test hook for redirecting diagnostics to a temporary folder.
    package static var _logDirectoryOverride: URL? {
        get {
            queueSynchronized {
                logDirectoryOverrideStorage
            }
        }
        set {
            queueSynchronized {
                logDirectoryOverrideStorage = newValue
            }
        }
    }

    /// Package-only test hook to drain queued asynchronous writes.
    package static func _flushForTesting() {
        queueSynchronized {}
    }

    /// Package-only test hook for synchronous crash-context writes.
    package static func _writeCrashContextSynchronouslyForTesting(_ message: String) {
        appendCrashContextSync(message)
    }

    /// Package-only test hook for reopening/switching the crash-context fd.
    package static func _switchCrashFDForTesting(to path: String) {
        switchCrashFD(to: path)
    }

    public static var logURL: URL {
        resolvedLogURL()
    }

    private static func resolvedLogURL() -> URL {
        // ~/Library on macOS; the app sandbox's Library on iOS.
        let dir = queueSynchronized {
            logDirectoryOverrideStorage
        } ?? {
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library", isDirectory: true)
            return library.appendingPathComponent("Logs/ReplyLocal", isDirectory: true)
        }()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("diagnostics.log")
    }

    public static func install() {
        guard !installed else { return }
        installed = true
        #if canImport(Darwin)
        crashFD = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        #endif
        log("=== launched pid=\(ProcessInfo.processInfo.processIdentifier) ===")

        NSSetUncaughtExceptionHandler { exception in
            // Exception path: synchronous raw-fd write so the final message lands
            // before process termination.
            Diagnostics.appendCrashContextSync(
                "UNCAUGHT EXCEPTION \(exception.name.rawValue): \(exception.reason ?? "")\n"
                + exception.callStackSymbols.joined(separator: "\n"))
        }

        #if canImport(Darwin)
        for sig in [SIGABRT, SIGSEGV, SIGILL, SIGBUS, SIGFPE, SIGTRAP] {
            signal(sig) { received in
                // Async-signal-safe: write a fixed StaticString (no allocation) to
                // the pre-opened fd, then re-raise the default handler.
                let message: StaticString = "\n*** ReplyLocal FATAL SIGNAL (in-process crash) ***\n"
                message.withUTF8Buffer { buffer in
                    if let base = buffer.baseAddress {
                        _ = Darwin.write(Diagnostics.crashFD, base, buffer.count)
                    }
                }
                signal(received, SIG_DFL)
                raise(received)
            }
        }
        #endif
    }

    /// Timestamped breadcrumb.
    public static func log(_ message: String) {
        append("[\(timestamp())] \(message)")
    }

    // Diagnostics write paths are intentionally split:
    // 1) signal path: zero-allocation StaticString + Darwin.write(crashFD) only.
    // 2) uncaught-exception path: synchronous Darwin.write(crashFD).
    // 3) normal path (log): async serial queue + rotation + best-effort FileHandle.
    /// Reopens crashFD to write to `newPath`. No-op when crashFD < 0.
    /// Success: open(newPath) -> assign -> close(old). Failure: retain old FD.
    private static func switchCrashFD(to newPath: String) {
        #if canImport(Darwin)
        guard crashFD >= 0 else { return }
        let newFD = open(newPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard newFD >= 0 else { return }
        let oldFD = crashFD
        crashFD = newFD
        _ = Darwin.close(oldFD)
        #endif
    }

    private static func appendCrashContextSync(_ message: String) {
        let line = message.hasSuffix("\n") ? message : message + "\n"
        guard let data = line.data(using: .utf8) else { return }
        #if canImport(Darwin)
        if crashFD >= 0 {
            data.withUnsafeBytes { raw in
                if let base = raw.baseAddress { _ = Darwin.write(crashFD, base, raw.count) }
            }
        }
        #endif
    }

    private static func append(_ message: String) {
        let line = message.hasSuffix("\n") ? message : message + "\n"
        guard let data = line.data(using: .utf8) else { return }
        // Never let breadcrumb writes crash the app: I/O is best-effort and all
        // errors are swallowed.
        writeQueue.async {
            let logURL = resolvedLogURL()
            rotateIfNeeded(logURL: logURL)
            append(data: data, to: logURL)
        }
    }

    private static func rotateIfNeeded(logURL: URL) {
        guard fileSize(at: logURL) > maxLogBytes else { return }
        let fileManager = FileManager.default
        let oldURL = logURL.appendingPathExtension("old")
        if fileManager.fileExists(atPath: oldURL.path) {
            try? fileManager.removeItem(at: oldURL)
        }
        do {
            try fileManager.moveItem(at: logURL, to: oldURL)
            // Keep crash context writes targeting the new live log inode.
            // This runs only on the normal serial queue path (never from signals).
            // Open-new -> assign -> close-old (not close-then-open): a signal
            // arriving in the gap between closing the old fd and opening the new
            // one would see crashFD pointing at a closed (or worse, since fd
            // numbers get recycled, some UNRELATED file's) descriptor and could
            // misdirect its write there. This ordering means a signal in the gap
            // sees either the old-but-still-valid fd or the new one — never a
            // dangling/recycled one.
            // crashFD is read unsynchronized from signal/exception paths; a torn
            // or stale read during this swap is acceptable because crash
            // diagnostics are best-effort.
            switchCrashFD(to: logURL.path)
        } catch {
            // Best effort: if rotation fails, keep appending to the current file.
        }
    }

    private static func append(data: Data, to url: URL) {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: url.path) {
            _ = fileManager.createFile(atPath: url.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                // Best-effort breadcrumb; swallow I/O errors.
            }
            return
        }
        try? data.write(to: url)
    }

    private static func fileSize(at url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value) ?? 0
    }

    private static func queueSynchronized<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: writeQueueSpecificKey) != nil {
            return body()
        }
        return writeQueue.sync(execute: body)
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}
