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
    /// Serializes breadcrumb writes so concurrent generate()/MainActor logs don't
    /// interleave or race on the file handle.
    private static let writeQueue = DispatchQueue(label: "ReplyLocal.Diagnostics")

    public static var logURL: URL {
        // ~/Library on macOS; the app sandbox's Library on iOS.
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library", isDirectory: true)
        let dir = library.appendingPathComponent("Logs/ReplyLocal", isDirectory: true)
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
            Diagnostics.append(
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

    private static func append(_ message: String) {
        let line = message.hasSuffix("\n") ? message : message + "\n"
        guard let data = line.data(using: .utf8) else { return }
        // Never let a breadcrumb write crash the app: the legacy FileHandle
        // seekToEndOfFile()/write(_:) raise *uncatchable* ObjC exceptions on I/O
        // error (e.g. disk full). Prefer the pre-opened O_APPEND fd (atomic, no
        // seek, returns -1 instead of throwing); otherwise use the throwing API.
        writeQueue.sync {
            #if canImport(Darwin)
            if crashFD >= 0 {
                data.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { _ = Darwin.write(crashFD, base, raw.count) }
                }
                return
            }
            #endif
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                do {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } catch { /* best-effort breadcrumb; swallow I/O errors */ }
            } else {
                try? data.write(to: logURL, options: .atomic)
            }
        }
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}
