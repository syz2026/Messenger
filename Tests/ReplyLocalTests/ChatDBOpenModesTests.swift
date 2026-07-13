import Foundation
import GRDB
import ReplyLocalCore

/// Lock-guarded result collector for the concurrent-rebuild test below — lets
/// two plain-GCD callback closures append their result without Swift 6 flagging
/// a captured-`var` data race (the closures aren't Swift concurrency tasks, so
/// they can't use structured concurrency's result-collection instead).
private final class ConcurrentIntBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int] = []

    func append(_ value: Int) {
        lock.lock()
        defer { lock.unlock() }
        values.append(value)
    }

    func snapshot() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

/// Covers `ChatDBMessageStore`'s three-step open chain (live → immutable URI →
/// snapshot copy) added to avoid multi-GB snapshot copies of a live, WAL-mode
/// `chat.db` (see TECHNICAL_REPORT.md "Known constraints").
func runChatDBOpenModesTests() {
    T.group("system SQLite compiles with SQLITE_USE_URI (canary for the immutable-URI open)") {
        let fixture = try ChatDBFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let probe = try DatabaseQueue(path: fixture.path)
        let options = try probe.read { db in try String.fetchAll(db, sql: "PRAGMA compile_options") }
        // GRDB 7.11.1's Configuration never sets SQLITE_OPEN_URI itself — the
        // immutable-URI open only works because Apple's system SQLite enables
        // URI filenames by default via this compile flag. If this ever stops
        // being true, the immutable-open step below would start silently
        // falling through to the snapshot copy (safe, but worth noticing).
        T.expect(options.contains { $0.uppercased().contains("USE_URI") },
                 "expected USE_URI in PRAGMA compile_options, got: \(options)")
    }

    T.group("forceImmutable: file:...?immutable=1 open succeeds and queries return correct data") {
        let fixture = try ChatDBFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = try ChatDBMessageStore(path: fixture.path, forceImmutable: true, snapshotOnFailure: false)
        let convos = try store.recentConversations(limit: 10)
        T.eq(convos.count, 2)
        T.eq(convos.first?.id, 2)
        let msgs = try store.messages(inChat: 1, limit: 50)
        T.eq(msgs.map(\.text), ["Hey, are we still on for dinner?", "Yes! 7pm?", "Perfect, see you then"])
    }

    T.group("forceSnapshot: temp-copy open still works (existing fallback path, unchanged behavior)") {
        let fixture = try ChatDBFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = try ChatDBMessageStore(path: fixture.path, forceSnapshot: true)
        let convos = try store.recentConversations(limit: 10)
        T.eq(convos.count, 2)
    }

    T.group("immutable-mode query failure triggers a one-shot rebuild-via-snapshot that recovers") {
        let fixture = try ChatDBFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        // Back up the valid bytes before corrupting the live path.
        let originalData = try Data(contentsOf: URL(fileURLWithPath: fixture.path))

        let store = try ChatDBMessageStore(path: fixture.path, forceImmutable: true, snapshotOnFailure: true)

        // Corrupt the inode the already-open immutable connection's file
        // descriptor points at (truncate via the path, which rewrites the same
        // inode's data in place — this is what a concurrent writer racing the
        // immutable reader looks like from SQLite's point of view).
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fixture.path))
        try handle.truncate(atOffset: 16)
        try handle.close()

        // Restore the live path to valid content *at a new inode* (delete +
        // recopy) before the store's rebuild-once retry re-reads it — this
        // models the live chat.db being consistent again by the time the
        // snapshot copy runs, which is the real-world case this retry exists
        // for (a WAL checkpoint mid-read, not permanent corruption).
        try FileManager.default.removeItem(atPath: fixture.path)
        try originalData.write(to: URL(fileURLWithPath: fixture.path))

        // The already-open immutable connection still has its original
        // (corrupted) inode open — confirming the corruption actually landed
        // where the store's connection will see it, not just at the path.
        let convos = try store.recentConversations(limit: 10)
        T.eq(convos.count, 2, "expected the rebuild-once retry to recover valid data after the immutable-mode read failed")
        let msgs = try store.messages(inChat: 1, limit: 50)
        T.eq(msgs.count, 3, "store should be fully usable (now in snapshot mode) after the one-shot rebuild")
    }

    T.group("forceImmutable: works when the path contains a space and a '#' (real-world temp dir names)") {
        // SQLite's URI parser treats '?', '&', '=', '#', and '%' specially.
        // Real temp/container directory names can legitimately contain a
        // space or '#' (e.g. sandboxed containers, user-renamed folders), so
        // lock in that the immutable-URI open still works for such paths.
        let fixture = try ChatDBFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let trickyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplyLocal chat db #1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: trickyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: trickyDir) }
        let trickyPath = trickyDir.appendingPathComponent("chat.db").path
        try FileManager.default.copyItem(atPath: fixture.path, toPath: trickyPath)

        let store = try ChatDBMessageStore(path: trickyPath, forceImmutable: true, snapshotOnFailure: false)
        let convos = try store.recentConversations(limit: 10)
        T.eq(convos.count, 2, "immutable-URI open should succeed for a path containing space + '#': \(trickyPath)")
    }

    T.group("concurrent failing immutable queries funnel through a single in-flight rebuild") {
        // Regression test for a reviewed race: two Task.detached callers on the
        // same store (mirroring AppState.refreshConversations/generate sharing
        // one ChatDBMessageStore) that both hit a failing immutable-mode query
        // near-simultaneously must not both pay for a snapshot copy. This is
        // deterministic by construction, not timing-dependent: whichever caller
        // loses the race either (a) observes `rebuildInProgress` and waits, or
        // (b) already sees the rebuilt `.snapshot` state and never attempts a
        // copy at all — either way, at most one new snapshot directory can ever
        // appear per trial, regardless of how the two threads happen to
        // interleave. Repeated across a few trials (with a start-gate
        // encouraging both callers to race close together) for extra
        // confidence that the concurrent path is actually being exercised.
        let trials = 5
        var totalNewRebuildDirs = 0

        for trial in 0..<trials {
            let fixture = try ChatDBFixture.make()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let originalData = try Data(contentsOf: URL(fileURLWithPath: fixture.path))
            let store = try ChatDBMessageStore(path: fixture.path, forceImmutable: true, snapshotOnFailure: true)

            // Corrupt the inode the store's already-open immutable connection
            // points at, then restore the live *path* to valid content at a
            // new inode (see the single-threaded rebuild test above for why).
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fixture.path))
            try handle.truncate(atOffset: 16)
            try handle.close()
            try FileManager.default.removeItem(atPath: fixture.path)
            try originalData.write(to: URL(fileURLWithPath: fixture.path))

            let tempDir = FileManager.default.temporaryDirectory.path
            let dirsBefore = Set(
                (try? FileManager.default.contentsOfDirectory(atPath: tempDir)) ?? []
            ).filter { $0.hasPrefix("ReplyLocal-chatdb-") }

            // Plain GCD (not Swift structured concurrency) so the start-gate
            // semaphore can actually block: `DispatchSemaphore.wait()` is
            // unavailable in async contexts under Swift 6, and this needs a
            // real blocking wait to release both callers together.
            let results = ConcurrentIntBox()
            let dispatchGroup = DispatchGroup()
            let startGate = DispatchSemaphore(value: 0)
            for _ in 0..<2 {
                dispatchGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    startGate.wait()
                    let value: Int
                    do { value = try store.recentConversations(limit: 10).count } catch { value = -1 }
                    results.append(value)
                    dispatchGroup.leave()
                }
            }
            // Both blocks are already enqueued; release them together rather
            // than one at a time.
            startGate.signal()
            startGate.signal()
            dispatchGroup.wait()

            T.eq(results.snapshot().sorted(), [2, 2], "trial \(trial): both callers should see recovered data")

            let dirsAfter = Set(
                (try? FileManager.default.contentsOfDirectory(atPath: tempDir)) ?? []
            ).filter { $0.hasPrefix("ReplyLocal-chatdb-") }
            let newDirs = dirsAfter.subtracting(dirsBefore)
            T.expect(newDirs.count <= 1,
                     "trial \(trial): expected at most one snapshot rebuild, got \(newDirs.count): \(newDirs)")
            totalNewRebuildDirs += newDirs.count
        }

        T.expect(totalNewRebuildDirs >= 1,
                 "expected at least one real rebuild across \(trials) trials (sanity check that the corruption technique actually triggers the rebuild path)")
    }

    T.group("URI open failure mode leaves no stray 'file:...' path anywhere") {
        // Documents the negative-branch check from the Step 1 experiment: even
        // though URIs are honored on this system, confirm that if a URI-style
        // path can't be resolved to a real file, SQLite fails cleanly instead
        // of silently creating something literally named "file:...".
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplyLocal-uri-negative-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingPath = dir.appendingPathComponent("does-not-exist.db").path
        let uri = "file:\(missingPath)?mode=ro&immutable=1"
        var config = Configuration()
        config.readonly = true

        do {
            _ = try DatabaseQueue(path: uri, configuration: config)
            T.expect(false, "expected opening a nonexistent URI target to fail")
        } catch {
            T.expect(true, "documented failure: \(error)")
        }

        let dirEntries = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        T.eq(dirEntries.filter { $0.hasPrefix("file:") }, [], "no stray 'file:...' entry in the temp dir")
        let cwd = FileManager.default.currentDirectoryPath
        let cwdEntries = (try? FileManager.default.contentsOfDirectory(atPath: cwd)) ?? []
        T.eq(cwdEntries.filter { $0.hasPrefix("file:") }, [], "no stray 'file:...' entry in the CWD")
    }
}
