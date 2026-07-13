import Foundation
import ReplyLocalCore

func runDiagnosticsAndDownloaderTests() {
    let fm = FileManager.default
    let crashContextDir = fm.temporaryDirectory
        .appendingPathComponent("ReplyLocalDiagnostics-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: crashContextDir, withIntermediateDirectories: true)
    defer {
        Diagnostics._logDirectoryOverride = nil
        try? fm.removeItem(at: crashContextDir)
    }

    T.group("diagnostics: writes remain ordered after async enqueue") {
        let testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplyLocalDiagnostics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        defer {
            Diagnostics._logDirectoryOverride = nil
            try? FileManager.default.removeItem(at: testDir)
        }

        Diagnostics._logDirectoryOverride = testDir
        let first = "ORDER-FIRST-\(UUID().uuidString)"
        let second = "ORDER-SECOND-\(UUID().uuidString)"

        Diagnostics.log(first)
        Diagnostics.log(second)
        Diagnostics._flushForTesting()

        let logURL = testDir.appendingPathComponent("diagnostics.log")
        let contents = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let firstRange = contents.range(of: first)
        let secondRange = contents.range(of: second)
        T.notNil(firstRange, "first line should be present")
        T.notNil(secondRange, "second line should be present")
        if let firstRange, let secondRange {
            T.expect(firstRange.lowerBound < secondRange.lowerBound, "lines should preserve enqueue order")
        }
    }

    T.group("diagnostics: rotates logs above 2MB and keeps latest lines in live file") {
        Diagnostics._logDirectoryOverride = crashContextDir
        Diagnostics.install()
        let payload = String(repeating: "x", count: 8192)
        for idx in 0..<300 {
            Diagnostics.log("ROTATE-\(idx)-\(payload)")
        }
        let finalMarker = "ROTATE-FINAL-\(UUID().uuidString)"
        Diagnostics.log(finalMarker)
        Diagnostics._flushForTesting()

        let liveURL = crashContextDir.appendingPathComponent("diagnostics.log")
        let oldURL = crashContextDir.appendingPathComponent("diagnostics.log.old")
        T.expect(fm.fileExists(atPath: oldURL.path), "expected rotated .old log file")

        let liveData = (try? Data(contentsOf: liveURL)) ?? Data()
        let liveText = String(data: liveData, encoding: .utf8) ?? ""
        T.expect(liveData.count < 1_048_576, "live log should restart small after rotation")
        T.expect(liveText.contains(finalMarker), "live log should include latest line after rotation")

        let crashMarker = "ROTATE-SYNC-CRASH-CONTEXT-\(UUID().uuidString)"
        Diagnostics._writeCrashContextSynchronouslyForTesting(crashMarker)
        let liveAfterCrash = (try? String(contentsOf: liveURL, encoding: .utf8)) ?? ""
        let oldAfterCrash = (try? String(contentsOf: oldURL, encoding: .utf8)) ?? ""
        T.expect(liveAfterCrash.contains(crashMarker), "post-rotation crash context should write to live log")
        T.expect(!oldAfterCrash.contains(crashMarker), "post-rotation crash context should not append to .old")
    }

    T.group("diagnostics: failed crashFD reopen retains prior live log fd") {
        Diagnostics._logDirectoryOverride = crashContextDir
        Diagnostics.install()
        let setupMarker = "REOPEN-SETUP-\(UUID().uuidString)"
        Diagnostics.log(setupMarker)
        Diagnostics._flushForTesting()

        let liveURL = crashContextDir.appendingPathComponent("diagnostics.log")
        let badPath = "/tmp/ReplyLocal-nonexistent-\(UUID().uuidString)/no/such/parent/diagnostics.log"
        Diagnostics._switchCrashFDForTesting(to: badPath)

        let crashMarker = "REOPEN-FAIL-RETAIN-FD-\(UUID().uuidString)"
        Diagnostics._writeCrashContextSynchronouslyForTesting(crashMarker)

        let liveText = (try? String(contentsOf: liveURL, encoding: .utf8)) ?? ""
        T.expect(liveText.contains(crashMarker),
                 "sync crash-context write should still reach prior live log when reopen fails")
    }

    T.group("diagnostics: crash-context helper writes synchronously without queue flush") {
        Diagnostics._logDirectoryOverride = crashContextDir
        let marker = "SYNC-CRASH-CONTEXT-\(UUID().uuidString)"
        Diagnostics._writeCrashContextSynchronouslyForTesting(marker)

        let liveURL = crashContextDir.appendingPathComponent("diagnostics.log")
        let liveText = (try? String(contentsOf: liveURL, encoding: .utf8)) ?? ""
        T.expect(liveText.contains(marker), "sync crash-context write should be immediately visible")
    }

    T.group("download progress throttle: forwards first, >=0.5% deltas, and terminal 1.0 once") {
        var throttle = ProgressThrottle()
        T.expect(throttle.shouldForward(0.0), "first callback should always forward")
        T.expect(!throttle.shouldForward(0.004), "sub-0.5% advance should be suppressed")
        T.expect(throttle.shouldForward(0.005), "0.5% advance should forward")
        T.expect(!throttle.shouldForward(0.009), "another sub-0.5% advance should be suppressed")
        T.expect(throttle.shouldForward(0.010), "next >=0.5% advance should forward")
        T.expect(throttle.shouldForward(1.0), "terminal progress should forward")
        T.expect(!throttle.shouldForward(1.0), "terminal progress should only forward once")
    }

    T.group("download progress throttle: regression values do not crash and still recover") {
        var throttle = ProgressThrottle()
        T.expect(throttle.shouldForward(0.6), "first callback should forward")
        T.expect(!throttle.shouldForward(0.59), "regression should not forward")
        T.expect(throttle.shouldForward(0.605), "recovered >=0.5% advance from last forwarded should pass")
    }
}
