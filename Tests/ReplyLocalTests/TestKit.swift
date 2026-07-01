import Foundation

/// Minimal assertion harness used by the ReplyLocalTests executable.
///
/// XCTest and swift-testing are not available with the Command Line Tools, so
/// tests are expressed as plain functions that call into this harness and the
/// runner exits non-zero if anything fails.
enum T {
    nonisolated(unsafe) static var passed = 0
    nonisolated(unsafe) static var failures: [String] = []

    static func group(_ name: String, _ body: () throws -> Void) {
        do {
            try body()
            print("✓ \(name)")
        } catch {
            let msg = "✗ \(name) threw: \(error)"
            failures.append(msg)
            print(msg)
        }
    }

    static func expect(_ condition: Bool,
                       _ message: @autoclosure () -> String = "",
                       file: StaticString = #fileID,
                       line: UInt = #line) {
        if condition {
            passed += 1
        } else {
            let msg = "  FAIL [\(file):\(line)] \(message())"
            failures.append(msg)
            print(msg)
        }
    }

    static func eq<V: Equatable>(_ a: V, _ b: V,
                                 _ message: @autoclosure () -> String = "",
                                 file: StaticString = #fileID,
                                 line: UInt = #line) {
        expect(a == b, "\(message()) — expected \(b), got \(a)", file: file, line: line)
    }

    static func notNil<V>(_ value: V?,
                          _ message: @autoclosure () -> String = "",
                          file: StaticString = #fileID,
                          line: UInt = #line) {
        expect(value != nil, "expected non-nil. \(message())", file: file, line: line)
    }

    private final class Box<V>: @unchecked Sendable { var value: V? }

    /// Runs an async operation synchronously so tests can exercise async APIs
    /// from the synchronous runner. The semaphore establishes the happens-before
    /// ordering for the boxed result.
    static func awaitResult<R>(_ operation: @escaping @Sendable () async -> Result<R, Error>) -> Result<R, Error> {
        let box = Box<Result<R, Error>>()
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            box.value = await operation()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value!
    }

    static func finish() -> Never {
        print("\n— \(passed) checks passed, \(failures.count) failed —")
        if !failures.isEmpty {
            print("\nFailures:")
            for f in failures { print(f) }
        }
        exit(failures.isEmpty ? 0 : 1)
    }
}
