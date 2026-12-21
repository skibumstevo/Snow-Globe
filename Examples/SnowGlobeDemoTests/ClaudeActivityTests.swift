import XCTest
@testable import SnowGlobe

/// Following Claude, tested without the real ~/.claude: the reader runs on a
/// scratch folder, the mapping on hand-made snapshots, the monitor on a fake source.
@MainActor
final class ClaudeActivityTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Reading the files

    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeActivityTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func write(_ text: String, to folder: URL, name: String, modified: Date? = nil) throws {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    func testReaderToleratesMissingAndOddFiles() throws {
        let missing = ClaudeSessionReader(sessionsFolder: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        XCTAssertFalse(missing.read().available, "A missing folder means Claude not found")

        let folder = try scratchFolder()
        let now = Date()
        try write(#"{"pid": 101, "sessionId": "s1", "status": "busy", "statusUpdatedAt": 1795000000000}"#, to: folder, name: "1.json")
        try write(#"{"pid": 102, "sessionId": "s2", "status": "idle"}"#, to: folder, name: "2.json")
        try write(#"{"pid": 103, "sessionId": "s3", "status": "thinking"}"#, to: folder, name: "3.json", modified: now)
        try write(#"{"pid": 104, "sessionId": "s4", "status": "thinking"}"#, to: folder, name: "4.json", modified: now - 60)
        try write(#"{"pid": 999, "sessionId": "gone", "status": "busy"}"#, to: folder, name: "5.json")
        try write(#"{"sessionId": "nopid", "status": "busy"}"#, to: folder, name: "6.json")
        try write("not json", to: folder, name: "7.json")
        try write(#"{"pid": "105", "status": "busy"}"#, to: folder, name: "8.json")   // renamed type
        try write(#"{"pid": 106}"#, to: folder, name: "9.json")                       // no status at all
        try write("ignored", to: folder, name: "notes.txt")
        var reader = ClaudeSessionReader(sessionsFolder: folder)
        reader.isAlive = { $0 != 999 }
        let result = reader.read(now: now)
        XCTAssertTrue(result.available)
        XCTAssertEqual(result.unreadableFiles, ["6.json", "7.json", "8.json"], "No pid, not JSON, and a pid of the wrong type")
        let byKey = Dictionary(uniqueKeysWithValues: result.sessions.map { ($0.key, $0) })
        XCTAssertEqual(byKey.count, 5, "The dead session is not counted")
        XCTAssertEqual(byKey["s1"]?.status, .busy)
        XCTAssertEqual(byKey["s1"]?.statusChangedAt, Date(timeIntervalSince1970: 1_795_000_000))
        XCTAssertEqual(byKey["s2"]?.status, .idle)
        XCTAssertEqual(byKey["s3"]?.status, .unknown(changedRecently: true))
        XCTAssertEqual(byKey["s4"]?.status, .unknown(changedRecently: false))
        XCTAssertEqual(byKey["9.json"]?.status, .starting,
                       "No status yet is a session starting; a missing session id falls back to the file name")
        XCTAssertNil(byKey["gone"])
    }

    /// The reader turns "waiting" into its own status and a missing
    /// "status" into a starting session. "waitingFor" (which in the terminal
    /// can hold a command or a path) is never kept: a marker in it appears
    /// nowhere in what the reader returns, the globe's state, the summary or
    /// the activity log.
    func testWaitingIsReadAndWaitingForIsNeverKept() throws {
        let folder = try scratchFolder()
        let marker = "MARKER-7f3a-do-not-keep"
        try write(#"{"pid": 301, "sessionId": "asking", "status": "waiting", "waitingFor": "approve Bash: rm \#(marker)"}"#,
                  to: folder, name: "1.json")
        try write(#"{"pid": 302, "sessionId": "starting"}"#, to: folder, name: "2.json")
        var reader = ClaudeSessionReader(sessionsFolder: folder)
        reader.isAlive = { _ in true }
        let result = reader.read()
        let byKey = Dictionary(uniqueKeysWithValues: result.sessions.map { ($0.key, $0) })
        XCTAssertEqual(byKey["asking"]?.status, .waiting)
        XCTAssertEqual(byKey["starting"]?.status, .starting)
        XCTAssertFalse(String(describing: result).contains(marker), "The reader kept waitingFor")

        let source = FakeSource()
        let log = try scratchFolder().appendingPathComponent("activity.log")
        let monitor = ClaudeActivityMonitor(source: source, logURL: log)
        monitor.start()
        source.send(ClaudeSnapshot(available: true, sessions: result.sessions,
                                transcriptsWriting: 0, unreadableFiles: result.unreadableFiles))
        XCTAssertEqual(monitor.state.needsYou, 1)
        XCTAssertEqual(monitor.state.summary, "2 sessions, 0 working, 1 needs you")
        XCTAssertFalse(String(describing: monitor.state).contains(marker))
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertFalse(text.contains(marker), "The log holds waitingFor")
        XCTAssertFalse(text.contains("approve"), "The log holds waitingFor")
        let entry = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(entry["needsYou"] as? Int, 1)
        XCTAssertEqual(entry["finished"] as? Int, 0, "A session that needs you is not counted as finished")
        XCTAssertEqual(entry["unknownStatusIgnored"] as? Int, 0)
    }

    /// A status file dated in the future (the clock was set back) is not
    /// "recent": an unknown status in it does not count as working.
    func testAFileDatedInTheFutureIsNotRecent() throws {
        let folder = try scratchFolder()
        let now = Date()
        try write(#"{"pid": 401, "sessionId": "future", "status": "thinking-v2"}"#, to: folder, name: "1.json", modified: now + 3600)
        try write(#"{"pid": 402, "sessionId": "fresh", "status": "thinking-v2"}"#, to: folder, name: "2.json", modified: now - 2)
        var reader = ClaudeSessionReader(sessionsFolder: folder)
        reader.isAlive = { _ in true }
        let byKey = Dictionary(uniqueKeysWithValues: reader.read(now: now).sessions.map { ($0.key, $0.status) })
        XCTAssertEqual(byKey["future"], .unknown(changedRecently: false), "A file from the future counted as recent")
        XCTAssertEqual(byKey["fresh"], .unknown(changedRecently: true))
    }

    /// A process id must be a whole number from 1 to Int32.max and not a
    /// Boolean; anything else makes the file unreadable, so a huge number
    /// cannot wrap onto a real, unrelated process.
    func testProcessIdsAreValidatedNotTruncated() throws {
        let folder = try scratchFolder()
        let live = Int64(getpid())
        let cases: [(name: String, pid: String, accepted: Bool)] = [
            ("one", "1", true),
            ("max", "\(Int32.max)", true),
            ("whole-float", "105.0", true),
            ("zero", "0", false),
            ("negative", "-7", false),
            ("above-max", "\(Int64(Int32.max) + 1)", false),
            ("wraps-to-live", "\(live + 4_294_967_296)", false),
            ("fraction", "105.5", false),
            ("boolean", "true", false),
        ]
        for item in cases {
            try write(#"{"pid": \#(item.pid), "sessionId": "\#(item.name)", "status": "busy"}"#, to: folder, name: "\(item.name).json")
        }
        var reader = ClaudeSessionReader(sessionsFolder: folder)
        reader.isAlive = { _ in true }
        reader.startTime = { _ in nil }
        let result = reader.read()
        XCTAssertEqual(Set(result.sessions.map(\.key)), Set(cases.filter(\.accepted).map(\.name)))
        XCTAssertEqual(Set(result.unreadableFiles), Set(cases.filter { !$0.accepted }.map { "\($0.name).json" }))

        // With the real liveness check, a pid that would wrap onto this very
        // process is still rejected.
        let real = try scratchFolder()
        try write(#"{"pid": \#(live + 4_294_967_296), "sessionId": "overflow", "status": "busy"}"#, to: real, name: "1.json")
        let overflow = ClaudeSessionReader(sessionsFolder: real).read()
        XCTAssertEqual(overflow.sessions.count, 0)
        XCTAssertEqual(overflow.unreadableFiles, ["1.json"])
    }

    /// A pid reused by another process is not the session. The
    /// file's procStart (UTC, as Claude writes it) must match the process's
    /// start time; a file without it, or a process whose start time cannot be
    /// read, falls back to the pid alone.
    func testAReusedPidIsNotTheSession() throws {
        let folder = try scratchFolder()
        try write(#"{"pid": 201, "sessionId": "same", "status": "busy", "procStart": "Sun Nov 22 04:24:38 2026"}"#, to: folder, name: "1.json")
        try write(#"{"pid": 202, "sessionId": "reused", "status": "busy", "procStart": "Sun Nov 22 04:24:38 2026"}"#, to: folder, name: "2.json")
        try write(#"{"pid": 203, "sessionId": "nostart", "status": "busy"}"#, to: folder, name: "3.json")
        try write(#"{"pid": 204, "sessionId": "odd", "status": "busy", "procStart": "yesterday"}"#, to: folder, name: "4.json")
        try write(#"{"pid": 205, "sessionId": "unknowable", "status": "busy", "procStart": "Sun Nov  2 04:24:38 2026"}"#, to: folder, name: "5.json")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let original = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 4, minute: 24, second: 38)))
        var reader = ClaudeSessionReader(sessionsFolder: folder)
        reader.isAlive = { _ in true }
        reader.startTime = { pid in
            switch pid {
            case 201: return original.addingTimeInterval(0.6)   // the same process
            case 202: return original.addingTimeInterval(7200)  // a later process with the old pid
            case 205: return nil
            default: return original
            }
        }
        let keys = Set(reader.read().sessions.map(\.key))
        XCTAssertEqual(keys, ["same", "nostart", "odd", "unknowable"])
        XCTAssertEqual(ClaudeSessionReader.parseProcStart("Sun Nov  2 04:24:38 2026"),
                       utc.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 4, minute: 24, second: 38)))
    }

    /// Files in the sessions folder other than *.json (Claude
    /// keeps .key files there) are listed by name but never opened.
    func testKeyFilesAreNeverOpened() throws {
        let folder = try scratchFolder()
        let live = getpid()
        try write(#"{"pid": \#(live), "sessionId": "real", "status": "idle"}"#, to: folder, name: "a.json")
        // Valid session JSON with a live pid: opening it would add a session.
        try write(#"{"pid": \#(live), "sessionId": "from-key", "status": "busy"}"#, to: folder, name: "a.key")
        try write("secret", to: folder, name: "b.key")
        var opened: [String] = []
        var reader = ClaudeSessionReader(sessionsFolder: folder)
        reader.readFile = { url in opened.append(url.lastPathComponent); return try? Data(contentsOf: url) }
        let result = reader.read()
        XCTAssertEqual(opened, ["a.json"])
        XCTAssertEqual(result.sessions.map(\.key), ["real"])
        XCTAssertEqual(result.unreadableFiles, [])
    }

    /// The reader opens regular files of at most 64 KiB only. A link named
    /// like a status file is not followed and a larger file is not read; each
    /// counts as unreadable. A good file beside them is read.
    func testOnlyRegularFilesOfAtMost64KiBAreRead() throws {
        let folder = try scratchFolder()
        let elsewhere = try scratchFolder()
        let live = getpid()
        try write(#"{"pid": \#(live), "sessionId": "good", "status": "idle"}"#, to: folder, name: "a.json")
        try write(#"{"pid": \#(live), "sessionId": "linked", "status": "busy"}"#, to: elsewhere, name: "real.json")
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("x.json"),
                                                   withDestinationURL: elsewhere.appendingPathComponent("real.json"))
        let padding = String(repeating: " ", count: 65_536)
        try write(#"{"pid": \#(live), "sessionId": "large", "status": "busy"}"# + padding, to: folder, name: "z.json")
        let largest = #"{"pid": \#(live), "sessionId": "largest", "status": "busy"}"#
        try write(largest + String(repeating: " ", count: 65_536 - largest.utf8.count), to: folder, name: "w.json")
        var reader = ClaudeSessionReader(sessionsFolder: folder)
        reader.isAlive = { _ in true }
        let result = reader.read()
        XCTAssertEqual(Set(result.sessions.map(\.key)), ["good", "largest"])
        XCTAssertEqual(Set(result.unreadableFiles), ["x.json", "z.json"])
    }

    /// A named pipe called like a status file does not hold the reading up
    /// and is not read.
    func testANamedPipeDoesNotHoldTheReadingUp() throws {
        let folder = try scratchFolder()
        try write(#"{"pid": \#(getpid()), "sessionId": "good", "status": "idle"}"#, to: folder, name: "a.json")
        let pipe = folder.appendingPathComponent("y.json")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        // Opening the pipe for writing, and closing it, frees a reader stuck on it.
        defer {
            let writer = open(pipe.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
        }
        var reader = ClaudeSessionReader(sessionsFolder: folder)
        reader.isAlive = { _ in true }
        let done = expectation(description: "the reading ends")
        let lock = NSLock()
        var result: (sessions: [String], unreadable: [String])?
        DispatchQueue.global().async {
            let read = reader.read()
            lock.lock(); result = (read.sessions.map(\.key), read.unreadableFiles); lock.unlock()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        lock.lock(); let seen = result; lock.unlock()
        XCTAssertEqual(seen?.sessions, ["good"])
        XCTAssertEqual(seen?.unreadable, ["y.json"])
    }

    // MARK: Watching transcripts, and the source

    /// Stands in for FSEvents: records what the source asks of it, can be told
    /// to fail, and can deliver a write on the source's queue, even after it
    /// was stopped (a late callback). It holds the queue it was given, so a
    /// test can wait for the work queued there.
    private final class FakeWatcher: TranscriptWatcher {
        var startResult: Bool
        private(set) var starts = 0, stops = 0
        /// Signaled at each start, so a test can wait without running the main queue.
        let started = DispatchSemaphore(value: 0)
        private var queue: DispatchQueue?
        private var onWrite: ((String) -> Void)?
        init(startResult: Bool) { self.startResult = startResult }
        func start(folder: URL, queue: DispatchQueue, onWrite: @escaping (String) -> Void) -> Bool {
            starts += 1
            self.queue = queue
            self.onWrite = onWrite
            started.signal()
            return startResult
        }
        func stop() { stops += 1 }
        func deliver(_ path: String) { queue?.sync { onWrite?(path) } }
        /// Waits until everything queued on the source's queue so far has run.
        func drain() { queue?.sync {} }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TimeInterval = 1_000
        var now: TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
        func advance(_ seconds: TimeInterval) { lock.lock(); value += seconds; lock.unlock() }
    }

    /// A scratch ~/.claude with empty sessions and projects folders.
    private func scratchClaude() throws -> URL {
        let claude = try scratchFolder()
        for name in ["sessions", "projects"] {
            try FileManager.default.createDirectory(at: claude.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        return claude
    }

    func testRecentWritesCountOnlyTranscriptsFromTheLastTenSeconds() {
        var writes = RecentWrites()
        let t: TimeInterval = 5_000   // seconds of system uptime
        writes.record(path: "/p/a.jsonl", at: t)
        writes.record(path: "/p/subagents/b.jsonl", at: t + 5)
        writes.record(path: "/p/a.jsonl", at: t + 6)   // same file again
        writes.record(path: "/p/c.json", at: t + 6)    // not a transcript
        XCTAssertEqual(writes.counts(at: t + 7).all, 2)
        XCTAssertEqual(writes.counts(at: t + 15.5).all, 1)
        XCTAssertEqual(writes.counts(at: t + 17).all, 0)
    }

    /// A transcript is a sub-agent's when a folder named `subagents` is on
    /// its path, however deep below it; a session's own is not. Sub-agents'
    /// leave the count with the window, as every transcript does.
    func testRecentWritesCountTheSubAgentsTranscriptsByTheirPath() {
        var writes = RecentWrites()
        let t: TimeInterval = 5_000
        let project = "/Users/someone/.claude/projects/-Users-someone-app"
        writes.record(path: "\(project)/session-1.jsonl", at: t)
        writes.record(path: "\(project)/session-1/subagents/agent-1.jsonl", at: t)
        writes.record(path: "\(project)/session-1/subagents/more/agent-2.jsonl", at: t + 5)
        writes.record(path: "\(project)/session-1/subagents/agent-1.meta.json", at: t + 5)   // not a transcript
        writes.record(path: "\(project)/subagents.jsonl", at: t + 5)   // a file of that name, not a folder
        XCTAssertEqual(writes.counts(at: t + 6).all, 4)
        XCTAssertEqual(writes.counts(at: t + 6).helpers, 2)
        XCTAssertEqual(writes.counts(at: t + 12).all, 2)
        XCTAssertEqual(writes.counts(at: t + 12).helpers, 1, "A sub-agent's transcript stayed beyond the window")
        XCTAssertEqual(writes.counts(at: t + 16).all, 0)
        XCTAssertEqual(writes.counts(at: t + 16).helpers, 0)
        XCTAssertFalse(RecentWrites.isSubagentTranscript("\(project)/session-1.jsonl"))
        XCTAssertTrue(RecentWrites.isSubagentTranscript("\(project)/session-1/subagents/agent-1.jsonl"))
    }

    /// The sub-agents' transcripts are counted by session, the session
    /// being the folder directly before the first `subagents` folder on the
    /// path, however deep below it the transcript lies; all from the same
    /// look as the other counts, and gone with the window.
    func testRecentWritesCountTheSubAgentsBySession() {
        var writes = RecentWrites()
        let t: TimeInterval = 5_000
        let project = "/Users/someone/.claude/projects/-Users-someone-app"
        writes.record(path: "\(project)/session-1.jsonl", at: t)
        writes.record(path: "\(project)/session-1/subagents/agent-1.jsonl", at: t)
        writes.record(path: "\(project)/session-1/subagents/agent-2.jsonl", at: t + 5)
        writes.record(path: "\(project)/session-1/subagents/workflows/run-1/agent-3.jsonl", at: t + 5)
        writes.record(path: "\(project)/session-2/subagents/agent-1.jsonl", at: t + 5)
        writes.record(path: "\(project)/session-3/subagents/x/subagents/agent-1.jsonl", at: t + 5)
        writes.record(path: "\(project)/session-1/subagents/agent-4.meta.json", at: t + 5)   // not a transcript
        let counts = writes.counts(at: t + 6)
        XCTAssertEqual(counts.all, 6)
        XCTAssertEqual(counts.helpers, 5)
        XCTAssertEqual(counts.helpersBySession, ["session-1": 3, "session-2": 1, "session-3": 1])
        XCTAssertEqual(writes.counts(at: t + 12).helpersBySession, ["session-1": 2, "session-2": 1, "session-3": 1],
                       "The window forgot the wrong transcript")
        XCTAssertEqual(writes.counts(at: t + 16), RecentWrites.Counts())

        XCTAssertEqual(RecentWrites.subagentSession("\(project)/session-1/subagents/agent-1.jsonl"), "session-1")
        XCTAssertEqual(RecentWrites.subagentSession("\(project)/session-1/subagents/a/b/agent-1.jsonl"), "session-1")
        XCTAssertNil(RecentWrites.subagentSession("\(project)/session-1.jsonl"), "A session's own transcript")
        XCTAssertNil(RecentWrites.subagentSession("\(project)/subagents.jsonl"), "A file of that name, not a folder")
        XCTAssertNil(RecentWrites.subagentSession("subagents/agent-1.jsonl"), "No folder before it")
        XCTAssertEqual(RecentWrites.subagentSession("/subagents/agent-1.jsonl"), nil)
    }

    /// Stopping the source (switching to Manual) forgets every transcript
    /// path at once, and a callback that arrives after the stop cannot put
    /// one back.
    func testStoppingForgetsTranscriptPathsAndALateCallbackCannotPutOneBack() throws {
        var made: [FakeWatcher] = []
        let clock = Clock()   // stands still, so no path leaves the window by time
        let source = ClaudeFileSource(claudeFolder: try scratchClaude(), makeWatcher: {
            let watcher = FakeWatcher(startResult: true)
            made.append(watcher)
            return watcher
        }, uptime: { clock.now })
        var latest: ClaudeSnapshot?
        var wanted: ((ClaudeSnapshot) -> Bool)?
        var arrived: XCTestExpectation?
        source.onSnapshot = { snapshot in
            latest = snapshot
            if wanted?(snapshot) == true { arrived?.fulfill() }
        }
        /// The first reading delivered from now on by the source's own timer
        /// that satisfies `condition`, within 5 seconds.
        func reading(where condition: @escaping (ClaudeSnapshot) -> Bool) throws -> ClaudeSnapshot {
            let reading = expectation(description: "a reading")
            reading.assertForOverFulfill = false
            wanted = condition
            arrived = reading
            wait(for: [reading], timeout: 5)
            arrived = nil
            wanted = nil
            return try XCTUnwrap(latest)
        }

        source.start()
        _ = try reading { _ in true }
        let watcher = try XCTUnwrap(made.first)
        watcher.deliver("/scratch/projects/p/session.jsonl")
        watcher.deliver("/scratch/projects/p/notes.txt")   // not a transcript: never kept
        // A reading made before the deliveries may still be on its way: wait
        // for one that shows the transcript, not for the next one.
        XCTAssertEqual(try reading { $0.transcriptsWriting == 1 }.transcriptsWriting, 1)

        source.stop()
        watcher.drain()
        XCTAssertEqual(watcher.stops, 1, "The watcher was not stopped")
        watcher.deliver("/scratch/projects/p/late.jsonl")
        source.start()
        // The new run's first reading: none of the old run's is delivered.
        XCTAssertEqual(try reading { _ in true }.transcriptsWriting, 0,
                       "Stopping kept transcript paths, or a late callback put one back")
        XCTAssertEqual(made.count, 2, "Starting again did not start a new watcher")
        source.stop()
        made.last?.drain()
    }

    /// The watched transcripts count the sub-agents' among those written,
    /// at the same moment, and forget them with the rest at a stop.
    func testWatchedTranscriptsCountTheSubAgentsAmongThoseWritten() throws {
        var made: [FakeWatcher] = []
        let clock = Clock()
        let transcripts = WatchedTranscripts(folder: try scratchClaude().appendingPathComponent("projects"),
                                             queue: DispatchQueue(label: "ClaudeActivityTests.transcripts"),
                                             makeWatcher: {
            let watcher = FakeWatcher(startResult: true)
            made.append(watcher)
            return watcher
        }, uptime: { clock.now })
        transcripts.keepWatching()
        let watcher = try XCTUnwrap(made.first)
        watcher.deliver("/scratch/projects/p/session.jsonl")
        watcher.deliver("/scratch/projects/p/session/subagents/agent-1.jsonl")
        clock.advance(5)
        watcher.deliver("/scratch/projects/p/session/subagents/agent-2.jsonl")
        XCTAssertEqual(transcripts.counts().all, 3)
        XCTAssertEqual(transcripts.counts().helpers, 2)
        XCTAssertEqual(transcripts.counts().helpersBySession, ["session": 2])
        clock.advance(5)
        XCTAssertEqual(transcripts.counts().all, 1)
        XCTAssertEqual(transcripts.counts().helpers, 1)
        XCTAssertEqual(transcripts.counts().helpersBySession, ["session": 1])
        transcripts.stop()
        XCTAssertEqual(transcripts.counts().all, 0)
        XCTAssertEqual(transcripts.counts().helpers, 0, "Stopping kept a sub-agent's transcript")
        XCTAssertEqual(transcripts.counts().helpersBySession, [:], "Stopping kept a sub-agent's session")
    }

    /// A watcher that fails to start is not kept. The watch says
    /// so, retries after 5 s, then 10, 20 and so on up to every 2 minutes
    /// (never every second), keeps a watcher that starts, and stops it.
    func testAWatcherThatFailsToStartIsRetriedWithGrowingPausesThenKept() throws {
        var made: [FakeWatcher] = []
        var failNext = true
        let clock = Clock()
        // Driven from the test's thread alone, as the source drives it from its queue.
        let transcripts = WatchedTranscripts(folder: try scratchClaude().appendingPathComponent("projects"),
                                             queue: DispatchQueue(label: "ClaudeActivityTests.transcripts"),
                                             makeWatcher: {
            let watcher = FakeWatcher(startResult: !failNext)
            made.append(watcher)
            return watcher
        }, uptime: { clock.now })

        transcripts.keepWatching()
        XCTAssertTrue(transcripts.failed)
        XCTAssertEqual(made.count, 1)
        // Pauses between attempts: 5, 10, 20, 40, 80, then 120 s at most.
        var attempts = 1
        for pause in [5.0, 10, 20, 40, 80, 120, 120] {
            var waited = 0.0
            while waited < pause - 1 {
                clock.advance(1); waited += 1
                transcripts.keepWatching()
                XCTAssertTrue(transcripts.failed)
                XCTAssertEqual(made.count, attempts, "Retried after \(waited) s; the pause should be \(pause) s")
            }
            clock.advance(1)
            transcripts.keepWatching()
            XCTAssertTrue(transcripts.failed)
            attempts += 1
            XCTAssertEqual(made.count, attempts, "No retry after a pause of \(pause) s")
        }

        failNext = false
        clock.advance(120)
        transcripts.keepWatching()
        XCTAssertFalse(transcripts.failed, "A watcher that started is still reported as failed")
        attempts += 1
        XCTAssertEqual(made.count, attempts)
        let working = try XCTUnwrap(made.last)
        working.deliver("/scratch/projects/p/session.jsonl")
        clock.advance(1)
        transcripts.keepWatching()
        XCTAssertEqual(transcripts.counts().all, 1)
        XCTAssertEqual(made.count, attempts, "A running watcher was replaced")

        transcripts.stop()
        XCTAssertEqual(working.stops, 1)
        XCTAssertEqual(made.dropLast().map(\.stops).reduce(0, +), 0, "A watcher that never started was stopped")
        // Starting again tries at once.
        transcripts.keepWatching()
        XCTAssertFalse(transcripts.failed)
        XCTAssertEqual(made.count, attempts + 1)
    }

    /// The real FSEvents watcher, on a scratch folder (never
    /// ~/.claude): it starts, reports a transcript written there, and reports
    /// nothing once stopped.
    func testTheRealWatcherSeesAWriteAndStopsCleanly() throws {
        let folder = try scratchFolder()
        let queue = DispatchQueue(label: "ClaudeActivityTests.watcher")
        let watcher = FSEventsTranscriptWatcher()
        let seen = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var paths: [String] = []
        XCTAssertTrue(watcher.start(folder: folder, queue: queue) { path in
            lock.lock(); paths.append(path); lock.unlock()
            if path.hasSuffix("a.jsonl") { seen.signal() }
        })
        // A stream that has not begun yet misses a write: write again until
        // one is reported, for 10 seconds at most.
        var reported = false
        for _ in 0..<20 where !reported {
            try "{}\n".write(to: folder.appendingPathComponent("a.jsonl"), atomically: false, encoding: .utf8)
            reported = seen.wait(timeout: .now() + 0.5) == .success
        }
        XCTAssertTrue(reported, "The write was not reported")
        queue.sync { watcher.stop() }
        lock.lock(); let before = paths.count; lock.unlock()
        try "{}\n".write(to: folder.appendingPathComponent("b.jsonl"), atomically: false, encoding: .utf8)
        Thread.sleep(forTimeInterval: 1.5)
        lock.lock(); let after = paths; lock.unlock()
        XCTAssertEqual(after.count, before, "A stopped watcher still reported \(after.suffix(after.count - before))")
    }

    /// A started source delivers its readings to onSnapshot by its own timer,
    /// and a reading says when the transcript watch could not start.
    func testAStartedSourceDeliversReadingsByItsOwnTimer() throws {
        let watcher = FakeWatcher(startResult: false)
        let source = ClaudeFileSource(claudeFolder: try scratchClaude(), makeWatcher: { watcher })
        let delivered = expectation(description: "a reading reaches onSnapshot")
        delivered.assertForOverFulfill = false
        source.onSnapshot = { snapshot in
            XCTAssertTrue(snapshot.available)
            XCTAssertTrue(snapshot.transcriptWatchFailed, "The reading does not say the watch failed")
            delivered.fulfill()
        }
        source.start()
        wait(for: [delivered], timeout: 3)
        source.stop()
        watcher.drain()
    }

    /// A started source goes on reading: a status changed after its first
    /// reading arrives by its own timer.
    func testAStartedSourceGoesOnReading() throws {
        let claude = try scratchClaude()
        let file = claude.appendingPathComponent("sessions").appendingPathComponent("1.json")
        func write(_ status: String) throws {
            try #"{"pid": \#(getpid()), "sessionId": "this", "status": "\#(status)"}"#
                .write(to: file, atomically: true, encoding: .utf8)
        }
        try write("busy")
        let watcher = FakeWatcher(startResult: true)
        let source = ClaudeFileSource(claudeFolder: claude, makeWatcher: { watcher })
        let first = expectation(description: "the first reading arrives")
        first.assertForOverFulfill = false
        let changed = expectation(description: "the changed status arrives")
        changed.assertForOverFulfill = false
        source.onSnapshot = { snapshot in
            switch snapshot.sessions.map(\.status) {
            case [.busy]: first.fulfill()
            case [.idle]: changed.fulfill()
            default: break
            }
        }
        source.start()
        wait(for: [first], timeout: 3)
        try write("idle")
        wait(for: [changed], timeout: 3)
        source.stop()
        watcher.drain()
    }

    /// A reading belongs to the run that made it. One made before a stop and
    /// a start that happen in the same turn of the main thread is not
    /// delivered to the next run, where it would be taken for that run's
    /// first reading (here: busy, then idle, a "finished" that never happened).
    func testAReadingFromBeforeAStopAndAStartIsNotDelivered() throws {
        let claude = try scratchClaude()
        let file = claude.appendingPathComponent("sessions").appendingPathComponent("1.json")
        func write(_ status: String) throws {
            try #"{"pid": \#(getpid()), "sessionId": "this", "status": "\#(status)"}"#
                .write(to: file, atomically: true, encoding: .utf8)
        }
        try write("busy")
        let watcher = FakeWatcher(startResult: true)
        let source = ClaudeFileSource(claudeFolder: claude, makeWatcher: { watcher })
        let monitor = ClaudeActivityMonitor(source: source)
        var seen: [ClaudeSession.Status] = []
        let delivered = expectation(description: "the new run's reading is delivered")
        delivered.assertForOverFulfill = false
        let forward = source.onSnapshot
        source.onSnapshot = { snapshot in
            seen += snapshot.sessions.map(\.status)
            forward?(snapshot)
            if snapshot.sessions.map(\.status) == [.idle] { delivered.fulfill() }
        }

        monitor.start()
        // Wait on the source's queue, never giving the main queue a turn,
        // until the first reading is made and its delivery queued.
        XCTAssertEqual(watcher.started.wait(timeout: .now() + 5), .success, "The source made no reading")
        watcher.drain()
        XCTAssertEqual(watcher.starts, 1, "The source made no reading")
        monitor.stop()
        try write("idle")
        monitor.start()
        wait(for: [delivered], timeout: 5)
        let finished = monitor.state.finished
        monitor.stop()
        watcher.drain()
        XCTAssertEqual(seen.first, .idle, "A reading from the run before was delivered: \(seen)")
        XCTAssertFalse(seen.contains(.busy), "A reading from the run before was delivered: \(seen)")
        XCTAssertEqual(finished, 0, "The old reading made the session look as if it had just finished")
    }

    // MARK: Working

    /// A working session's particle, as the mapper lists it.
    private func bead(_ name: String) -> SnowGlobeContextItem {
        SnowGlobeContextItem(id: name, hue: ClaudeLook.workingHue, form: .bead)
    }

    /// A working session has a bead from the first reading, also one that
    /// was working before watching started: busy, or a status this code
    /// does not know on a file just written. The counts, the summary and the
    /// log keep their meaning; the log's `contextItems` counts the bead.
    func testAWorkingSessionHasABeadFromTheFirstReading() throws {
        var mapper = ClaudeActivityMapper()
        let first = mapper.update(snapshot([session("a", .busy, changed: start - 3600), session("b", .idle),
                                            session("c", .unknown(changedRecently: true)),
                                            session("d", .unknown(changedRecently: false)), session("e", .starting)]),
                                  now: start)
        XCTAssertEqual(first.contextItems, [bead("claude-1"), bead("claude-2")],
                       "Only the two working sessions have a particle, and it is a bead of the working hue")
        XCTAssertEqual(first.summary, "5 sessions, 2 working, 1 with an unknown status")
        XCTAssertEqual(first.finished, 0)
        XCTAssertEqual(first.needsYou, 0)
        let still = mapper.update(snapshot([session("a", .busy), session("b", .idle),
                                            session("c", .unknown(changedRecently: true))]), now: start + 1)
        XCTAssertEqual(still.contextItems, first.contextItems, "A bead keeps its name while its session works")

        let log = try scratchFolder().appendingPathComponent("activity.log")
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source, logURL: log)
        monitor.start()
        source.send(snapshot([session("a", .busy)]))
        let entry = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: log)) as? [String: Any])
        XCTAssertEqual(entry["contextItems"] as? Int, 1, "The log does not count the bead")
        XCTAssertEqual(entry["finished"] as? Int, 0)
        XCTAssertEqual(entry["needsYou"] as? Int, 0)
    }

    /// A bead whose session asks becomes the needs-you particle under the
    /// same name; one whose session goes idle directly after busy becomes
    /// the finished one under the same name. So the globe grows the bead
    /// into the other particle in place.
    func testABeadThatAsksOrFinishesKeepsItsName() {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .busy), session("b", .busy)]), now: start)
        let changed = mapper.update(snapshot([session("a", .waiting), session("b", .idle)]), now: start + 1)
        XCTAssertEqual(changed.contextItems, [
            SnowGlobeContextItem(id: "claude-1", emphasis: .attention, hue: ClaudeLook.needsYouHue),
            SnowGlobeContextItem(id: "claude-2", hue: ClaudeLook.finishedHue),
        ])
        XCTAssertEqual(changed.summary, "2 sessions, 0 working, 1 needs you, 1 finished")
        XCTAssertEqual(changed.contextItems.map(\.form), [.large, .large])

        // A finished session that asks keeps its name too, as before.
        let asking = mapper.update(snapshot([session("a", .waiting), session("b", .waiting)]), now: start + 2)
        XCTAssertEqual(asking.contextItems.map(\.id), ["claude-1", "claude-2"])
        XCTAssertEqual(asking.contextItems.map(\.hue), [ClaudeLook.needsYouHue, ClaudeLook.needsYouHue])
    }

    /// An answer, to a session that needs you or to one that has finished:
    /// its particle is listed as committed (it breaks up) and the session,
    /// working again, has a bead under a new name in the same reading.
    func testAnAnswerListsTheOldNameCommittedAndANewBeadAtOnce() {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .waiting), session("b", .busy)]), now: start)
        _ = mapper.update(snapshot([session("a", .waiting), session("b", .idle)]), now: start + 1)
        let answered = mapper.update(snapshot([session("a", .busy), session("b", .unknown(changedRecently: true))]),
                                     now: start + 2)
        XCTAssertEqual(answered.contextItems, [
            bead("claude-4"), bead("claude-5"),
            SnowGlobeContextItem(id: "claude-1", state: .committed),
            SnowGlobeContextItem(id: "claude-2", state: .committed),
        ])
        XCTAssertEqual(answered.summary, "2 sessions, 2 working")
        XCTAssertEqual(answered.finished, 0)
        XCTAssertEqual(answered.needsYou, 0)
    }

    /// A bead fades (is no longer listed) for any reading other than
    /// working, waiting, or idle directly after busy: idle after a status
    /// this code does not know makes no finished particle, and neither do a
    /// session starting or one that ends.
    func testABeadFadesForAnyOtherReading() {
        var unknown = ClaudeActivityMapper()
        _ = unknown.update(snapshot([session("a", .busy)]), now: start)
        _ = unknown.update(snapshot([session("a", .unknown(changedRecently: true))]), now: start + 1)
        let idle = unknown.update(snapshot([session("a", .idle)]), now: start + 2)
        XCTAssertEqual(idle.contextItems, [], "Idle after an unknown status kept the bead or made a finished particle")
        XCTAssertEqual(idle.finished, 0)

        for later: [ClaudeSession] in [[session("a", .starting)], [session("a", .unknown(changedRecently: false))], []] {
            var mapper = ClaudeActivityMapper()
            _ = mapper.update(snapshot([session("a", .busy), session("b", .busy)]), now: start)
            let state = mapper.update(snapshot(later + [session("b", .busy)]), now: start + 1)
            XCTAssertEqual(state.contextItems, [bead("claude-2")], "The bead stayed for \(later.map(\.status))")
            // Working again afterwards: a bead under a new name.
            let again = mapper.update(snapshot([session("a", .busy), session("b", .busy)]), now: start + 2)
            XCTAssertEqual(again.contextItems, [bead("claude-2"), bead("claude-3")])
        }
    }

    // MARK: Needs you

    /// Claude Code writes "waiting" while it waits for the user (a question
    /// or a permission prompt). Such a session gets a pulsing "needs you"
    /// particle at once, adds nothing to the activity, and is not reported as
    /// an unknown status.
    func testAWaitingSessionNeedsYouAndIsNotAnUnknownStatus() {
        var mapper = ClaudeActivityMapper()
        let state = mapper.update(snapshot([session("a", .waiting), session("b", .busy)]), now: start)
        XCTAssertEqual(state.needsYou, 1)
        XCTAssertEqual(state.working, 1, "A waiting session is not working")
        XCTAssertEqual(state.activity, Float(1 - exp(-0.35)), accuracy: 1e-6)
        XCTAssertEqual(state.unknownIgnored, 0)
        XCTAssertEqual(state.summary, "2 sessions, 1 working, 1 needs you")
        XCTAssertEqual(state.contextItems.count, 2, "The particle that needs you, and the working session's bead")
        XCTAssertEqual(state.contextItems.first?.state, .pending)
        XCTAssertEqual(state.contextItems.first?.emphasis, .attention)
    }

    /// A session already waiting when watching starts gets its particle
    /// on the first look (the file says so; no transition is needed), and it
    /// stays, with the globe connected and calm, for as long as the file says
    /// "waiting": no 30-minute limit.
    func testASessionAlreadyWaitingAtStartGetsOneThatLastsWhileItWaits() {
        var mapper = ClaudeActivityMapper(settleAfter: 600)
        let first = mapper.update(snapshot([session("a", .waiting, changed: start - 7200)]), now: start)
        XCTAssertEqual(first.contextItems.map(\.emphasis), [.attention])
        XCTAssertTrue(first.connected)
        for minutes in [11.0, 31, 120] {
            let later = mapper.update(snapshot([session("a", .waiting, changed: start - 7200)]), now: start + minutes * 60)
            XCTAssertTrue(later.connected, "Settled while a session needs the user (\(minutes) min)")
            XCTAssertEqual(later.activity, 0)
            XCTAssertEqual(later.contextItems, first.contextItems, "The particle changed or vanished at \(minutes) min")
            XCTAssertEqual(later.summary, "1 session, 0 working, 1 needs you")
        }
        let ended = mapper.update(snapshot([]), now: start + 7300)
        XCTAssertTrue(ended.contextItems.isEmpty, "A session that ended keeps no particle")
    }

    /// A file with no "status" yet (seen for a moment while a session
    /// starts) is a session, neither working nor waiting, and not reported as
    /// an unknown status.
    func testAStartingSessionIsCountedButNotUnknown() {
        var mapper = ClaudeActivityMapper()
        let state = mapper.update(snapshot([session("a", .starting), session("b", .idle, changed: start)]), now: start)
        XCTAssertEqual(state.sessions, 2)
        XCTAssertEqual(state.working, 0)
        XCTAssertEqual(state.needsYou, 0)
        XCTAssertEqual(state.unknownIgnored, 0)
        XCTAssertEqual(state.summary, "2 sessions, 0 working")
        XCTAssertTrue(state.contextItems.isEmpty)
    }

    // MARK: Finished

    func testAFinishedSessionWaitsUntilItIsAnswered() {
        var mapper = ClaudeActivityMapper()
        // The first look only establishes what is busy: no particle yet.
        XCTAssertTrue(mapper.update(snapshot([session("a", .idle)]), now: start).contextItems.isEmpty)
        _ = mapper.update(snapshot([session("a", .busy)]), now: start + 1)
        let waiting = mapper.update(snapshot([session("a", .idle)]), now: start + 2)
        XCTAssertEqual(waiting.contextItems.count, 1)
        XCTAssertEqual(waiting.contextItems.first?.state, .pending)
        XCTAssertEqual(waiting.finished, 1)
        XCTAssertTrue(waiting.summary.contains("1 finished"), waiting.summary)
        XCTAssertEqual(waiting.contextItems.first?.emphasis, .normal, "A finished session does not pulse")
        let id = waiting.contextItems.first!.id
        // The user answers: the session works again and the particle breaks up.
        let answered = mapper.update(snapshot([session("a", .busy)]), now: start + 10)
        XCTAssertEqual(answered.contextItems, [bead("claude-4"), SnowGlobeContextItem(id: id, state: .committed)])
        XCTAssertEqual(answered.finished, 0)
        // The committed entry is dropped a few seconds later.
        XCTAssertEqual(mapper.update(snapshot([session("a", .busy)]), now: start + 14).contextItems, [bead("claude-4")])
    }

    func testWaitingEndsWithTheSessionOrAfterHalfAnHour() {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .busy), session("b", .busy)]), now: start)
        let two = mapper.update(snapshot([session("a", .idle), session("b", .idle)]), now: start + 1)
        XCTAssertEqual(two.contextItems.count, 2)
        let ended = mapper.update(snapshot([session("b", .idle)]), now: start + 2)
        XCTAssertEqual(ended.contextItems.count, 1, "A session that ended keeps no particle")
        let expired = mapper.update(snapshot([session("b", .idle)]), now: start + 1 + 30 * 60)
        XCTAssertTrue(expired.contextItems.isEmpty, "A waiting particle lasts at most 30 minutes")
    }

    /// A status file caught in the middle of a rewrite is "no news"
    /// for a few seconds: the session, its waiting particle and its busy state
    /// are kept, and the summary does not flash "unreadable".
    func testAnUnreadableReadIsNoNewsForAFewTicks() {
        var mapper = ClaudeActivityMapper()
        func seen(_ status: ClaudeSession.Status) -> ClaudeSnapshot {
            snapshot([ClaudeSession(key: "a", status: status, statusChangedAt: nil, file: "a.json")])
        }
        let unreadable = ClaudeSnapshot(available: true, sessions: [], transcriptsWriting: 0,
                                     unreadableFiles: ["a.json"])
        _ = mapper.update(seen(.busy), now: start)
        let waiting = mapper.update(seen(.idle), now: start + 1)
        XCTAssertEqual(waiting.finished, 1)
        for tick in 2...4 {
            let midWrite = mapper.update(unreadable, now: start + Double(tick))
            XCTAssertEqual(midWrite.finished, 1, "A half-written file deleted the waiting particle")
            XCTAssertEqual(midWrite.sessions, 1)
            XCTAssertFalse(midWrite.summary.contains("unreadable"), midWrite.summary)
        }
        let stillBroken = mapper.update(unreadable, now: start + 5)
        XCTAssertEqual(stillBroken.sessions, 0, "A file that stays unreadable is reported")
        XCTAssertTrue(stillBroken.summary.contains("1 unreadable"), stillBroken.summary)

        // A busy -> idle change hidden behind one unreadable tick is still seen.
        var other = ClaudeActivityMapper()
        _ = other.update(seen(.busy), now: start)
        _ = other.update(unreadable, now: start + 1)
        XCTAssertEqual(other.update(seen(.idle), now: start + 2).finished, 1)
    }

    // MARK: Answered

    /// waiting -> busy means the user answered: the particle breaks up
    /// (committed), as a finished one does. waiting -> idle means the turn
    /// ended without going on (denied, interrupted): the same particle stops
    /// pulsing, becomes an ordinary finished particle, and the 30-minute rule
    /// starts then.
    func testAnsweringCommitsAndATurnThatEndsLeavesAFinishedParticle() throws {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .busy)]), now: start)
        let asking = mapper.update(snapshot([session("a", .waiting)]), now: start + 1)
        let id = try XCTUnwrap(asking.contextItems.first?.id)
        let answered = mapper.update(snapshot([session("a", .busy)]), now: start + 5)
        XCTAssertEqual(answered.contextItems.map(\.id), ["claude-3", id])
        XCTAssertEqual(answered.contextItems.last?.state, .committed)
        XCTAssertEqual(answered.needsYou, 0)
        XCTAssertEqual(answered.finished, 0, "Answering must not leave a finished particle behind")

        var other = ClaudeActivityMapper()
        let waiting = other.update(snapshot([session("b", .waiting)]), now: start)
        let waitingID = try XCTUnwrap(waiting.contextItems.first?.id)
        let denied = other.update(snapshot([session("b", .idle)]), now: start + 600)
        XCTAssertEqual(denied.contextItems, [SnowGlobeContextItem(id: waitingID, state: .pending, emphasis: .normal,
                                                                  hue: ClaudeLook.finishedHue)],
                       "The same particle, no longer pulsing")
        XCTAssertEqual(denied.needsYou, 0)
        XCTAssertEqual(denied.finished, 1)
        XCTAssertEqual(denied.summary, "1 session, 0 working, 1 finished")
        let stillThere = other.update(snapshot([session("b", .idle)]), now: start + 600 + 29 * 60)
        XCTAssertEqual(stillThere.contextItems.count, 1, "The 30 minutes start when the wait ends")
        let expired = other.update(snapshot([session("b", .idle)]), now: start + 600 + 31 * 60)
        XCTAssertTrue(expired.contextItems.isEmpty)
    }

    /// A session that works again loses its finished particle, whatever was
    /// read in between: a missing status (starting) or an unknown one between
    /// idle and busy does not leave "1 working, 1 finished".
    func testASessionThatWorksAgainLosesItsFinishedParticleWhateverCameBetween() throws {
        for between: ClaudeSession.Status in [.starting, .unknown(changedRecently: false), .unknown(changedRecently: true)] {
            var mapper = ClaudeActivityMapper()
            _ = mapper.update(snapshot([session("a", .busy)]), now: start)
            let finished = mapper.update(snapshot([session("a", .idle)]), now: start + 1)
            let id = try XCTUnwrap(finished.contextItems.first?.id)
            XCTAssertEqual(finished.finished, 1)
            _ = mapper.update(snapshot([session("a", between)]), now: start + 2)
            let resumed = mapper.update(snapshot([session("a", .busy)]), now: start + 3)
            XCTAssertEqual(resumed.working, 1)
            XCTAssertEqual(resumed.finished, 0, "Busy again but still finished, through \(between)")
            XCTAssertEqual(resumed.summary, "1 session, 1 working", "Through \(between)")
            XCTAssertEqual(resumed.contextItems, [bead("claude-3"), SnowGlobeContextItem(id: id, state: .committed)],
                           "The finished particle did not break up, through \(between)")
        }
    }

    /// A status this code does not know, on a file just written, counts as
    /// working. Its finished particle breaks up as answered (one session is
    /// not "1 working, 1 finished"), but it was not seen busy, so idle
    /// afterwards is not finished again.
    func testASessionCountedAsWorkingIsNotAlsoFinished() throws {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .busy)]), now: start)
        let finished = mapper.update(snapshot([session("a", .idle)]), now: start + 1)
        let id = try XCTUnwrap(finished.contextItems.first?.id)
        let unknown = mapper.update(snapshot([session("a", .unknown(changedRecently: true))]), now: start + 2)
        XCTAssertEqual(unknown.working, 1)
        XCTAssertEqual(unknown.finished, 0)
        XCTAssertEqual(unknown.summary, "1 session, 1 working")
        XCTAssertEqual(unknown.contextItems, [bead("claude-3"), SnowGlobeContextItem(id: id, state: .committed)],
                       "The finished particle did not break up")
        let idleAgain = mapper.update(snapshot([session("a", .idle)]), now: start + 3)
        XCTAssertEqual(idleAgain.finished, 0, "Idle after a status that is not busy was taken for finished")
        XCTAssertEqual(idleAgain.contextItems.filter { $0.state == .pending }, [])
    }

    /// The same for a session that needs you: its particle breaks up as
    /// answered. It was not seen busy, so idle afterwards is not finished.
    func testANeedsYouSessionCountedAsWorkingIsAnswered() throws {
        var mapper = ClaudeActivityMapper()
        let asking = mapper.update(snapshot([session("a", .waiting)]), now: start)
        let id = try XCTUnwrap(asking.contextItems.first?.id)
        let unknown = mapper.update(snapshot([session("a", .unknown(changedRecently: true))]), now: start + 1)
        XCTAssertEqual(unknown.needsYou, 0)
        XCTAssertEqual(unknown.contextItems, [bead("claude-2"), SnowGlobeContextItem(id: id, state: .committed)],
                       "The needs-you particle did not break up as answered")
        let idle = mapper.update(snapshot([session("a", .idle)]), now: start + 2)
        XCTAssertEqual(idle.finished, 0)
        XCTAssertEqual(idle.summary, "1 session, 0 working")
    }

    /// A session first seen with a status this code does not know, on a file
    /// just written, and then idle was not seen to finish: no particle.
    func testASessionFirstSeenWithAnUnknownStatusIsNotFinishedWhenIdle() {
        var mapper = ClaudeActivityMapper()
        let unknown = mapper.update(snapshot([session("a", .unknown(changedRecently: true))]), now: start)
        XCTAssertEqual(unknown.working, 1)
        let idle = mapper.update(snapshot([session("a", .idle)]), now: start + 1)
        XCTAssertEqual(idle.finished, 0, "Nothing was seen to finish")
        XCTAssertEqual(idle.contextItems, [])
        XCTAssertEqual(idle.summary, "1 session, 0 working")
    }

    // MARK: In shape as well as color

    /// The items of a reading with one session that needs you, one that has
    /// finished and one at work, by a mapper with the setting as given.
    private func needsYouFinishedAndWorking(differentiatingWithoutColor: Bool) -> [SnowGlobeContextItem] {
        var mapper = ClaudeActivityMapper()
        mapper.differentiatesWithoutColor = differentiatingWithoutColor
        _ = mapper.update(snapshot([session("a", .busy), session("b", .busy), session("c", .busy)]), now: start)
        return mapper.update(snapshot([session("a", .waiting), session("b", .idle), session("c", .busy)]), now: start + 1)
            .contextItems
    }

    /// With the setting on, the needs-you particle ripples as well as pulsing
    /// in amber, and the finished one is a ring in mint; the working one is
    /// the blue bead it always is. Off, each is as it always was.
    func testDifferentiatingWithoutColorGivesTheNeedsYouParticleARippleAndTheFinishedOneARing() {
        XCTAssertEqual(needsYouFinishedAndWorking(differentiatingWithoutColor: true), [
            SnowGlobeContextItem(id: "claude-1", emphasis: .attentionWithRipple, hue: ClaudeLook.needsYouHue),
            SnowGlobeContextItem(id: "claude-2", hue: ClaudeLook.finishedHue, form: .ring),
            bead("claude-3"),
        ])
        XCTAssertEqual(needsYouFinishedAndWorking(differentiatingWithoutColor: false), [
            SnowGlobeContextItem(id: "claude-1", emphasis: .attention, hue: ClaudeLook.needsYouHue),
            SnowGlobeContextItem(id: "claude-2", hue: ClaudeLook.finishedHue),
            bead("claude-3"),
        ])
        XCTAssertFalse(ClaudeActivityMapper().differentiatesWithoutColor, "The setting is on by default")
    }

    /// The setting changed between two readings: at the next reading the
    /// same particles, under the same names, have the other look, and
    /// nothing else changes: no flurry, no breakup, the same summary.
    func testChangingTheSettingChangesOnlyTheLookAtTheNextReading() {
        var mapper = ClaudeActivityMapper()
        let sessions = [session("a", .waiting), session("b", .idle), session("c", .busy)]
        _ = mapper.update(snapshot([session("a", .busy), session("b", .busy), session("c", .busy)]), now: start)
        _ = mapper.update(snapshot(sessions), now: start + 1)
        // Long enough for the flurries of that reading to be over.
        let plain = mapper.update(snapshot(sessions), now: start + 1 + SnowGlobeFlurry.duration + 1)
        XCTAssertEqual(plain.flurries, [], "Precondition: no flurry left from before")
        mapper.differentiatesWithoutColor = true
        let shaped = mapper.update(snapshot(sessions), now: start + 1 + SnowGlobeFlurry.duration + 2)
        XCTAssertEqual(shaped.contextItems.map(\.id), plain.contextItems.map(\.id), "The setting gave the particles new names")
        XCTAssertEqual(shaped.contextItems.map(\.emphasis), [.attentionWithRipple, .normal, .normal])
        XCTAssertEqual(shaped.contextItems.map(\.form), [.large, .ring, .bead])
        XCTAssertEqual(shaped.contextItems.map(\.hue), plain.contextItems.map(\.hue))
        XCTAssertTrue(shaped.contextItems.allSatisfy { $0.state == .pending }, "The change broke a particle up")
        XCTAssertEqual(shaped.flurries, [], "The change made a flurry")
        XCTAssertEqual(shaped.summary, plain.summary)
        mapper.differentiatesWithoutColor = false
        let back = mapper.update(snapshot(sessions), now: start + 1 + SnowGlobeFlurry.duration + 3)
        XCTAssertEqual(back.contextItems, plain.contextItems, "Switched off, the particles did not look as before")
        XCTAssertEqual(back.flurries, [])
    }

    /// A needs-you particle whose session goes idle (denied, interrupted)
    /// becomes a ring under its name and stops rippling.
    func testANeedsYouParticleThatGoesIdleBecomesARing() throws {
        var mapper = ClaudeActivityMapper()
        mapper.differentiatesWithoutColor = true
        let waiting = mapper.update(snapshot([session("a", .waiting)]), now: start)
        let item = try XCTUnwrap(waiting.contextItems.first)
        XCTAssertEqual(item.emphasis, .attentionWithRipple)
        let denied = mapper.update(snapshot([session("a", .idle)]), now: start + 5)
        XCTAssertEqual(denied.contextItems, [SnowGlobeContextItem(id: item.id, hue: ClaudeLook.finishedHue, form: .ring)])
    }

    /// The monitor gives its setting to its mapper, at once and over a stop
    /// and a start.
    func testTheMonitorKeepsTheSettingOverAStop() {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        XCTAssertFalse(monitor.differentiatesWithoutColor)
        monitor.differentiatesWithoutColor = true
        monitor.start()
        source.send(snapshot([session("a", .waiting)]))
        XCTAssertEqual(monitor.state.contextItems.map(\.emphasis), [.attentionWithRipple])
        monitor.stop()
        monitor.start()
        source.send(snapshot([session("a", .waiting)]))
        XCTAssertEqual(monitor.state.contextItems.map(\.emphasis), [.attentionWithRipple], "The setting was lost at the stop")
        XCTAssertTrue(monitor.differentiatesWithoutColor)
        monitor.differentiatesWithoutColor = false
        source.send(snapshot([session("a", .waiting)]))
        XCTAssertEqual(monitor.state.contextItems.map(\.emphasis), [.attention], "Switched off, the next reading still rippled")
    }

    // MARK: Followers and the wide ripple

    /// A reading with these sessions, and each session's sub-agents at work
    /// as `helpers` (all of them sub-agents' transcripts being written).
    private func reading(_ sessions: [ClaudeSession], helpers: [String: Int]) -> ClaudeSnapshot {
        var reading = snapshot(sessions, writing: sessions.count + helpers.values.reduce(0, +))
        reading.helpersWriting = helpers.values.reduce(0, +)
        reading.helpersBySession = helpers
        return reading
    }

    private func followers(_ count: Int) -> SnowGlobeContextItem.Followers {
        SnowGlobeContextItem.Followers(count: count, hue: ClaudeLook.helpersHue)
    }

    /// With the setting on, a working session's bead has its sub-agents as
    /// followers in the sub-agents' violet, as many as were counted (the
    /// globe draws four at most); a session with none has none. Off, no
    /// bead has any, and a change of the setting shows at the next reading
    /// on the same beads.
    func testABeadHasItsSessionsSubAgentsAsFollowersOnlyWithTheSetting() {
        var mapper = ClaudeActivityMapper()
        mapper.differentiatesWithoutColor = true
        let sessions = [session("a", .busy), session("b", .busy), session("c", .busy)]
        let shaped = mapper.update(reading(sessions, helpers: ["a": 2, "c": 6]), now: start)
        XCTAssertEqual(shaped.contextItems, [
            SnowGlobeContextItem(id: "claude-1", hue: ClaudeLook.workingHue, form: .bead, followers: followers(2)),
            bead("claude-2"),
            SnowGlobeContextItem(id: "claude-3", hue: ClaudeLook.workingHue, form: .bead, followers: followers(6)),
        ])
        XCTAssertEqual(shaped.helpers, 8, "The accent's count changed")
        XCTAssertNotNil(shaped.accent, "The violet in the rings stays")
        let fewer = mapper.update(reading(sessions, helpers: ["a": 1]), now: start + 1)
        XCTAssertEqual(fewer.contextItems.map { $0.followers?.count }, [1, nil, nil])

        mapper.differentiatesWithoutColor = false
        let plain = mapper.update(reading(sessions, helpers: ["a": 2, "c": 6]), now: start + 2)
        XCTAssertEqual(plain.contextItems, [bead("claude-1"), bead("claude-2"), bead("claude-3")],
                       "Switched off, a bead kept its followers or a new name")
        XCTAssertNotNil(plain.accent)
        mapper.differentiatesWithoutColor = true
        let again = mapper.update(reading(sessions, helpers: ["b": 3]), now: start + 3)
        XCTAssertEqual(again.contextItems.map(\.id), ["claude-1", "claude-2", "claude-3"])
        XCTAssertEqual(again.contextItems.map { $0.followers?.count }, [nil, 3, nil])
        XCTAssertEqual(again.flurries, [], "The setting made a flurry")
    }

    /// The followers stay with the session: its particle keeps them under the
    /// same name as the bead comes to need you or finishes while its
    /// sub-agents still write, and loses them when they stop. A session
    /// beyond the six places, which has no particle, gives none to another.
    /// A count for a key that no session has is not used.
    func testASessionsParticleKeepsItsFollowersWhateverItIs() {
        var mapper = ClaudeActivityMapper()
        mapper.differentiatesWithoutColor = true
        let working = mapper.update(reading([session("a", .busy), session("b", .busy)], helpers: ["a": 2, "b": 1]),
                                    now: start)
        XCTAssertEqual(working.contextItems.map { $0.followers?.count }, [2, 1])
        let changed = mapper.update(reading([session("a", .waiting), session("b", .idle)], helpers: ["a": 2, "b": 1]),
                                    now: start + 1)
        XCTAssertEqual(changed.contextItems, [
            SnowGlobeContextItem(id: "claude-1", emphasis: .attentionWithRipple, hue: ClaudeLook.needsYouHue,
                                 followers: followers(2)),
            SnowGlobeContextItem(id: "claude-2", hue: ClaudeLook.finishedHue, form: .ring, followers: followers(1)),
        ], "The needs-you and the finished particle did not keep their sessions' followers")
        XCTAssertEqual(changed.helpers, 3, "Precondition: the sub-agents are still counted")
        let fewer = mapper.update(reading([session("a", .waiting), session("b", .idle)], helpers: ["a": 1]),
                                  now: start + 2)
        XCTAssertEqual(fewer.contextItems.map(\.id), ["claude-1", "claude-2"], "Precondition: the same particles")
        XCTAssertEqual(fewer.contextItems.map { $0.followers?.count }, [1, nil])

        var crowded = ClaudeActivityMapper()
        crowded.differentiatesWithoutColor = true
        let keys = (0..<7).map { "s\($0)" }
        let seven = crowded.update(reading(keys.map { session($0, .busy) }, helpers: ["s6": 3, "gone": 2, "": 1]), now: start)
        XCTAssertEqual(seven.contextItems, (1...6).map { bead("claude-\($0)") },
                       "The seventh session's sub-agents, or a session that is not open, gave a particle followers")
    }

    /// With the setting on, the newest flurry of a reading carries its one
    /// wide ripple: from the particle that changed when exactly one did,
    /// whether it appeared or became the needs-you or the finished one.
    func testTheNewestFlurryRipplesFromTheOneParticleThatChanged() {
        var mapper = ClaudeActivityMapper()
        mapper.differentiatesWithoutColor = true
        _ = mapper.update(snapshot([session("a", .idle), session("b", .busy)]), now: start)
        let started = mapper.update(snapshot([session("a", .busy), session("b", .busy)]), now: start + 10)
        XCTAssertEqual(started.contextItems.map(\.id), ["claude-1", "claude-2"])
        XCTAssertEqual(started.flurries.map(\.ripple), [.item("claude-2")], "A session that starts work")
        let asking = mapper.update(snapshot([session("a", .busy), session("b", .waiting)]), now: start + 20)
        XCTAssertEqual(asking.flurries.map(\.ripple), [.item("claude-1")], "A bead that comes to need you")
        let done = mapper.update(snapshot([session("a", .idle), session("b", .waiting)]), now: start + 30)
        XCTAssertEqual(done.flurries.map(\.ripple), [.item("claude-2")], "A bead that finishes")
        let denied = mapper.update(snapshot([session("a", .idle), session("b", .idle)]), now: start + 40)
        XCTAssertEqual(denied.flurries.map(\.ripple), [.item("claude-1")], "A needs-you particle that becomes the finished one")
        let waiting = mapper.update(snapshot([session("a", .idle), session("b", .idle), session("c", .waiting)]), now: start + 50)
        XCTAssertEqual(waiting.flurries.map(\.ripple), [.item(waiting.contextItems[0].id)], "A session that needs you at once")
        // The ripple is the flurry's for as long as it is listed.
        let later = mapper.update(snapshot([session("a", .idle), session("b", .idle), session("c", .waiting)]), now: start + 52)
        XCTAssertEqual(later.flurries, waiting.flurries)
    }

    /// Several particles that change in one reading, whether they do the
    /// same or different things, send one ripple from the middle, with the
    /// newest flurry only; so does one that changes without a place among
    /// the six (a seventh session that starts work).
    func testSeveralChangesOrOneWithoutAPlaceRippleFromTheMiddle() {
        var mapper = ClaudeActivityMapper()
        mapper.differentiatesWithoutColor = true
        _ = mapper.update(snapshot([session("a", .idle), session("b", .idle)]), now: start)
        let both = mapper.update(snapshot([session("a", .busy), session("b", .busy)]), now: start + 10)
        XCTAssertEqual(both.flurries.map(\.ripple), [.center], "Two sessions that start work")
        let kinds = mapper.update(snapshot([session("a", .waiting), session("b", .idle)]), now: start + 20)
        XCTAssertEqual(kinds.flurries.map(\.hue), [ClaudeLook.finishedHue, ClaudeLook.needsYouHue], "Precondition: two kinds")
        XCTAssertEqual(kinds.flurries.map(\.ripple), [nil, .center], "One ripple a reading, with the newest flurry")

        var crowded = ClaudeActivityMapper()
        crowded.differentiatesWithoutColor = true
        let keys = (0..<7).map { "s\($0)" }
        _ = crowded.update(snapshot(keys.dropLast().map { session($0, .busy) } + [session("s6", .idle)]), now: start)
        let seventh = crowded.update(snapshot(keys.map { session($0, .busy) }), now: start + 10)
        XCTAssertEqual(seventh.contextItems, (1...6).map { bead("claude-\($0)") }, "Precondition: no bead for the seventh")
        XCTAssertEqual(seventh.flurries.map(\.ripple), [.center])
    }

    /// No ripple without a flurry: none at the first reading, none for an
    /// answer (beside a change, the ripple leaves the particle that
    /// changed), none for a change that says nothing.
    func testNoFlurryNoRipple() {
        var mapper = ClaudeActivityMapper()
        mapper.differentiatesWithoutColor = true
        let first = mapper.update(snapshot([session("a", .busy), session("b", .waiting), session("c", .idle)]), now: start)
        XCTAssertEqual(first.flurries, [], "The first reading")
        let answered = mapper.update(snapshot([session("a", .busy), session("b", .busy), session("c", .idle)]), now: start + 10)
        XCTAssertEqual(answered.flurries, [], "An answer")
        let still = mapper.update(snapshot([session("a", .busy), session("b", .busy), session("c", .idle)]), now: start + 20)
        XCTAssertEqual(still.flurries, [])
        let both = mapper.update(snapshot([session("a", .waiting), session("b", .busy), session("c", .busy)]), now: start + 30)
        XCTAssertEqual(both.flurries.map(\.ripple), [nil, .center], "Precondition: two change")
        let answerAndChange = mapper.update(snapshot([session("a", .busy), session("b", .waiting), session("c", .busy)]),
                                            now: start + 40)
        let asking = answerAndChange.contextItems.first { $0.emphasis != .normal }
        XCTAssertEqual(answerAndChange.flurries.map(\.ripple), [asking.map { .item($0.id) }],
                       "An answer beside one change took the ripple from it")
    }

    /// With the setting off the state is what it always was: no item has
    /// followers and no flurry a ripple, whatever happens; and a flurry
    /// that rippled loses its ripple once the setting is turned off.
    func testWithoutTheSettingNothingHasFollowersOrARipple() {
        var plain = ClaudeActivityMapper()
        var shaped = ClaudeActivityMapper()
        shaped.differentiatesWithoutColor = true
        let readings: [[ClaudeSession]] = [
            [session("a", .idle), session("b", .busy)],
            [session("a", .busy), session("b", .busy)],
            [session("a", .waiting), session("b", .idle), session("c", .busy)],
            [session("a", .busy), session("b", .busy), session("c", .busy)],
        ]
        for (index, sessions) in readings.enumerated() {
            let helpers = ["a": 1, "b": 4, "c": 9]
            let off = plain.update(reading(sessions, helpers: helpers), now: start + 2 * Double(index))
            let on = shaped.update(reading(sessions, helpers: helpers), now: start + 2 * Double(index))
            XCTAssertTrue(off.contextItems.allSatisfy { $0.followers == nil }, "Reading \(index)")
            if index == 2 {
                XCTAssertEqual(on.contextItems.map { $0.followers?.count }, [1, 4, 9],
                               "Precondition: the needs-you, the finished and the working particle have followers")
            }
            XCTAssertTrue(off.flurries.allSatisfy { $0.ripple == nil }, "Reading \(index)")
            // The setting's shapes taken away, the rest is the same.
            var plainShapes = on
            plainShapes.contextItems = on.contextItems.map { shaped in
                var item = shaped
                item.followers = nil
                if item.emphasis == .attentionWithRipple { item.emphasis = .attention }
                if item.form == .ring { item.form = .large }
                return item
            }
            plainShapes.flurries = on.flurries.map { var flurry = $0; flurry.ripple = nil; return flurry }
            XCTAssertEqual(plainShapes, off, "Reading \(index): the setting changed more than the shapes")
        }
        XCTAssertTrue(shaped.update(reading(readings[3], helpers: [:]), now: start + 7).flurries.contains { $0.ripple != nil },
                      "Precondition: a flurry still listed has a ripple")
        shaped.differentiatesWithoutColor = false
        XCTAssertTrue(shaped.update(reading(readings[3], helpers: [:]), now: start + 8).flurries.allSatisfy { $0.ripple == nil },
                      "Switched off, a listed flurry kept its ripple")
    }

    // MARK: Settling

    func testClaudeMissingOrNoSessionsDisconnects() {
        var mapper = ClaudeActivityMapper()
        let missing = mapper.update(.notFound, now: start)
        XCTAssertFalse(missing.connected)
        XCTAssertEqual(missing.summary, "Claude not found")
        let empty = mapper.update(snapshot([]), now: start)
        XCTAssertFalse(empty.connected)
        XCTAssertEqual(empty.activity, 0)
        XCTAssertEqual(empty.summary, "No Claude sessions")
    }

    func testIdleIsCalmUntilTheSettleTime() {
        var mapper = ClaudeActivityMapper(settleAfter: 600)
        // Went idle two minutes ago: connected, no activity.
        let recent = mapper.update(snapshot([session("a", .idle, changed: start - 120)]), now: start)
        XCTAssertTrue(recent.connected)
        XCTAssertEqual(recent.activity, 0)
        XCTAssertEqual(recent.summary, "1 session, 0 working")
        // Eleven minutes after the last work: settled.
        let later = mapper.update(snapshot([session("a", .idle, changed: start - 120)]), now: start + 540)
        XCTAssertFalse(later.connected)
        XCTAssertTrue(later.summary.hasSuffix("· settled"), later.summary)
        // Idle since long before the app started: settled at once.
        var fresh = ClaudeActivityMapper(settleAfter: 600)
        XCTAssertFalse(fresh.update(snapshot([session("b", .idle, changed: start - 3600)]), now: start).connected)
    }

    /// While a session waits for the user, the globe stays connected and
    /// calm (activity 0, not settled) so its particle stays visible, until the
    /// session is answered, ends, or reaches the 30-minute limit.
    func testAWaitingSessionKeepsTheGlobeAwakeForHalfAnHour() {
        var mapper = ClaudeActivityMapper(settleAfter: 600)
        _ = mapper.update(snapshot([session("a", .busy)]), now: start)
        let waiting = mapper.update(snapshot([session("a", .idle)]), now: start + 1)
        XCTAssertEqual(waiting.contextItems.count, 1)
        for minutes in [11.0, 20, 29] {
            let later = mapper.update(snapshot([session("a", .idle)]), now: start + 1 + minutes * 60)
            XCTAssertTrue(later.connected, "Settled while a session waits (\(minutes) min)")
            XCTAssertEqual(later.activity, 0)
            XCTAssertEqual(later.contextItems, waiting.contextItems, "The waiting particle vanished at \(minutes) min")
            XCTAssertFalse(later.summary.contains("settled"), later.summary)
        }
        let expired = mapper.update(snapshot([session("a", .idle)]), now: start + 1 + 31 * 60)
        XCTAssertTrue(expired.contextItems.isEmpty)
        XCTAssertFalse(expired.connected, "With nothing waiting and all idle for 30 min, the snow settles")
    }

    /// Intervals use a monotonic clock. Setting the wall clock back
    /// an hour neither keeps the globe working nor postpones settling.
    func testIntervalsIgnoreWallClockChanges() {
        var mapper = ClaudeActivityMapper(settleAfter: 600)
        // Work seen through a transcript write (no busy -> idle, so no waiting particle).
        _ = mapper.update(snapshot([session("a", .idle)], writing: 1), now: start, uptime: 1_000)
        let back = mapper.update(snapshot([session("a", .idle)]), now: start - 3600 + 601, uptime: 1_601)
        XCTAssertFalse(back.connected, "Settling waited for the wall clock to catch up")
        var writes = RecentWrites()
        writes.record(path: "/p/a.jsonl", at: 500)
        XCTAssertEqual(writes.counts(at: 509).all, 1)
        XCTAssertEqual(writes.counts(at: 511).all, 0)
    }

    /// Losing the sessions folder forgets everything, the idle clock too:
    /// what follows is read as a fresh mapper reads it. Kept, the clock of an
    /// old session idle for an hour would settle the snow at once for a
    /// session idle since a minute ago.
    func testLosingTheSessionsFolderForgetsTheIdleClock() {
        var mapper = ClaudeActivityMapper(settleAfter: 600)
        _ = mapper.update(snapshot([session("old", .idle, changed: start - 3600)]), now: start, uptime: 10_000)
        _ = mapper.update(.notFound, now: start + 1, uptime: 10_001)
        let recent = snapshot([session("new", .idle, changed: start - 60)])
        var fresh = ClaudeActivityMapper(settleAfter: 600)
        let expected = fresh.update(recent, now: start + 2, uptime: 10_002)
        XCTAssertTrue(expected.connected)
        XCTAssertEqual(mapper.update(recent, now: start + 2, uptime: 10_002), expected)
    }

    /// Transcripts written while there is no session do not move the idle
    /// clock: a session idle for an hour that appears next is read as a
    /// fresh mapper reads it, and the snow settles.
    func testWritesWithoutASessionDoNotKeepALaterIdleSessionUp() {
        var mapper = ClaudeActivityMapper(settleAfter: 600)
        _ = mapper.update(snapshot([], writing: 2), now: start, uptime: 10_000)
        let idle = snapshot([session("a", .idle, changed: start - 3600)])
        var fresh = ClaudeActivityMapper(settleAfter: 600)
        let expected = fresh.update(idle, now: start + 1, uptime: 10_001)
        XCTAssertFalse(expected.connected)
        XCTAssertEqual(mapper.update(idle, now: start + 1, uptime: 10_001), expected)
    }

    /// Without a session there is nothing to follow, whatever transcripts
    /// are being written.
    func testWithoutASessionTheSnowIsNotUpWhateverIsWritten() {
        var mapper = ClaudeActivityMapper(settleAfter: 600)
        let state = mapper.update(snapshot([], writing: 2), now: start)
        XCTAssertEqual(state.summary, "No Claude sessions")
        XCTAssertFalse(state.connected)
        XCTAssertEqual(state.contextItems, [])
    }

    // MARK: The effort

    func testActivityRisesWithStreams() {
        var mapper = ClaudeActivityMapper()
        let one = mapper.update(snapshot([session("a", .busy), session("b", .idle)]), now: start)
        XCTAssertTrue(one.connected)
        XCTAssertEqual(one.activity, Float(1 - exp(-0.35)), accuracy: 1e-6)
        XCTAssertEqual(one.summary, "2 sessions, 1 working")
        // Sub-agent transcripts count as streams when there are more of them.
        let three = mapper.update(snapshot([session("a", .busy), session("b", .idle)], writing: 3), now: start + 1)
        XCTAssertEqual(three.streams, 3)
        XCTAssertEqual(three.activity, Float(1 - exp(-1.05)), accuracy: 1e-6)
        XCTAssertEqual(three.summary, "2 sessions, 1 working, 3 streams writing")
        XCTAssertGreaterThan(three.activity, one.activity)
    }

    func testUnknownStatusCountsOnlyWhenRecent() {
        var mapper = ClaudeActivityMapper()
        let recent = mapper.update(snapshot([session("a", .unknown(changedRecently: true))]), now: start)
        XCTAssertEqual(recent.working, 1)
        XCTAssertGreaterThan(recent.activity, 0)
        let stale = mapper.update(snapshot([session("a", .unknown(changedRecently: false))], unreadable: 2), now: start + 1)
        XCTAssertEqual(stale.working, 0)
        XCTAssertEqual(stale.unknownIgnored, 1)
        XCTAssertEqual(stale.summary, "1 session, 0 working, 1 with an unknown status, 2 unreadable",
                       "A format change must show in the summary")
    }

    /// With no session there is no effort, whatever transcripts are written.
    func testWithoutASessionThereIsNoEffort() {
        var mapper = ClaudeActivityMapper()
        let state = mapper.update(snapshot([], writing: 2), now: start)
        XCTAssertEqual(state.activity, 0)
        XCTAssertFalse(state.connected)
    }

    // MARK: The six places

    /// With more than six particles wanted, "needs you" ones come first,
    /// and finished ones give way so that a "needs you" particle is shown.
    func testNeedsYouParticlesComeFirst() {
        var mapper = ClaudeActivityMapper()
        let keys = (0..<7).map { "s\($0)" }
        _ = mapper.update(snapshot(keys.map { session($0, .busy) }), now: start)
        let finished = mapper.update(snapshot(keys.dropLast().map { session($0, .idle) } + [session("s6", .busy)]), now: start + 1)
        XCTAssertEqual(finished.contextItems.count, 6)
        let asking = mapper.update(snapshot(keys.dropLast().map { session($0, .idle) } + [session("s6", .waiting)]), now: start + 2)
        XCTAssertEqual(asking.contextItems.first?.emphasis, .attention, "The needs-you particle is listed first")
        XCTAssertEqual(asking.contextItems.filter { $0.state == .pending }.count, 6,
                       "Six pending particles at most, so the needs-you one gets a slot")
        XCTAssertEqual(asking.finished, 6, "Finished sessions are still counted")
        XCTAssertEqual(asking.summary, "7 sessions, 0 working, 1 needs you, 6 finished")
    }

    /// Beads take only the places that needs-you and finished particles
    /// leave free, the oldest first. A working session without a place keeps
    /// its name, so that it is listed when it asks or finishes.
    func testBeadsTakeThePlacesThatAreLeftFree() {
        var mapper = ClaudeActivityMapper()
        let keys = (0..<7).map { "s\($0)" }
        let working = mapper.update(snapshot(keys.map { session($0, .busy) }), now: start)
        XCTAssertEqual(working.contextItems, (1...6).map { bead("claude-\($0)") }, "Seven working sessions, six beads")
        XCTAssertEqual(working.summary, "7 sessions, 7 working")

        // The seventh, without a place, asks: the amber first, and the youngest bead gives way.
        let asking = mapper.update(snapshot(keys.dropLast().map { session($0, .busy) } + [session("s6", .waiting)]),
                                   now: start + 1)
        XCTAssertEqual(asking.contextItems, [SnowGlobeContextItem(id: "claude-7", emphasis: .attention, hue: ClaudeLook.needsYouHue)]
                       + (1...5).map { bead("claude-\($0)") })

        // Or it finishes: listed as finished, before the beads.
        var other = ClaudeActivityMapper()
        _ = other.update(snapshot(keys.map { session($0, .busy) }), now: start)
        let finished = other.update(snapshot(keys.dropLast().map { session($0, .busy) } + [session("s6", .idle)]),
                                    now: start + 1)
        XCTAssertEqual(finished.contextItems, [SnowGlobeContextItem(id: "claude-7", hue: ClaudeLook.finishedHue)]
                       + (1...5).map { bead("claude-\($0)") })
        XCTAssertEqual(finished.summary, "7 sessions, 6 working, 1 finished")

        // An older bead stands first, whatever the keys of the sessions.
        var later = ClaudeActivityMapper()
        _ = later.update(snapshot([session("z", .busy)]), now: start)
        let both = later.update(snapshot([session("a", .busy), session("z", .busy)]), now: start + 1)
        XCTAssertEqual(both.contextItems, [bead("claude-1"), bead("claude-2")])
    }

    // MARK: Flurries

    /// The hues of the flurries listed after `readings`, taken ten seconds
    /// apart so that each reading's flurries are over before the next.
    private func flurryHues(after readings: [ClaudeSession]...) -> [Float] {
        var mapper = ClaudeActivityMapper()
        var state = ClaudeGlobeState.initial
        for (index, reading) in readings.enumerated() {
            state = mapper.update(snapshot(reading), now: start + 10 * Double(index))
        }
        return state.flurries.map(\.hue)
    }

    /// Each change of a session's particle that says something has just
    /// happened makes a flurry of its color.
    func testAChangeOfASessionsParticleMakesTheFlurryOfItsColor() {
        let blue = ClaudeLook.workingHue, amber = ClaudeLook.needsYouHue, mint = ClaudeLook.finishedHue
        XCTAssertEqual(flurryHues(after: [session("a", .idle)], [session("a", .busy)]), [blue], "Nothing, then working")
        XCTAssertEqual(flurryHues(after: [session("a", .idle)], [session("a", .unknown(changedRecently: true))]), [blue],
                       "Nothing, then a status counted as working")
        XCTAssertEqual(flurryHues(after: [session("a", .idle)], [session("a", .waiting)]), [amber], "Nothing, then waiting")
        XCTAssertEqual(flurryHues(after: [session("a", .busy)], [session("a", .waiting)]), [amber], "A bead, then waiting")
        XCTAssertEqual(flurryHues(after: [session("a", .busy)], [session("a", .idle)], [session("a", .waiting)]), [amber],
                       "Finished, then waiting")
        XCTAssertEqual(flurryHues(after: [session("a", .busy)], [session("a", .idle)]), [mint], "A bead, then idle after busy")
        XCTAssertEqual(flurryHues(after: [session("a", .waiting)], [session("a", .idle)]), [mint], "Needs you, then idle")
    }

    /// An answer says itself by its breakup, and a change that says nothing
    /// (a bead that fades, a particle that stays) makes no flurry.
    func testAnAnswerAndAChangeThatSaysNothingMakeNoFlurry() {
        XCTAssertEqual(flurryHues(after: [session("a", .waiting)], [session("a", .busy)]), [], "Needs you, then answered")
        XCTAssertEqual(flurryHues(after: [session("a", .busy)], [session("a", .idle)], [session("a", .busy)]), [],
                       "Finished, then answered")
        XCTAssertEqual(flurryHues(after: [session("a", .busy)], [session("a", .unknown(changedRecently: true))],
                                  [session("a", .idle)]), [], "A bead that fades")
        XCTAssertEqual(flurryHues(after: [session("a", .busy)], [session("a", .busy)]), [], "A bead that stays")
        XCTAssertEqual(flurryHues(after: [session("a", .waiting)], [session("a", .waiting)]), [], "Needs you, still")
        XCTAssertEqual(flurryHues(after: [session("a", .busy)], []), [], "A session that ends")
    }

    /// What was already so when following began has not just happened: the
    /// first reading, and the first after Claude was not found, make none.
    func testTheFirstReadingMakesNoFlurry() {
        var mapper = ClaudeActivityMapper()
        let sessions = [session("a", .busy), session("b", .waiting), session("c", .idle)]
        let first = mapper.update(snapshot(sessions), now: start)
        XCTAssertEqual(first.contextItems.count, 2, "Precondition: a bead and an amber particle")
        XCTAssertEqual(first.flurries, [])

        _ = mapper.update(snapshot([session("a", .waiting), session("b", .waiting), session("c", .idle)]), now: start + 1)
        let missing = mapper.update(.notFound, now: start + 2)
        XCTAssertEqual(missing.flurries, [], "Claude not found, and a flurry still listed")
        let found = mapper.update(snapshot(sessions), now: start + 3)
        XCTAssertEqual(found.contextItems.count, 2)
        XCTAssertEqual(found.flurries, [], "The first reading after Claude was not found made a flurry")
        let next = mapper.update(snapshot([session("a", .idle), session("b", .waiting), session("c", .busy)]), now: start + 4)
        XCTAssertEqual(next.flurries.map(\.hue), [ClaudeLook.workingHue, ClaudeLook.finishedHue], "The reading after it does")
    }

    /// Several sessions doing one thing in one reading make one flurry;
    /// different things make one each, blue, mint and amber in that order.
    func testOneFlurryForEachThingThatHappensInAReading() {
        XCTAssertEqual(flurryHues(after: [session("a", .idle), session("b", .idle)], [session("a", .busy), session("b", .busy)]),
                       [ClaudeLook.workingHue], "Two sessions that start work")
        XCTAssertEqual(flurryHues(after: [session("a", .busy), session("b", .busy)], [session("a", .waiting), session("b", .waiting)]),
                       [ClaudeLook.needsYouHue], "Two sessions that come to need you")
        XCTAssertEqual(flurryHues(after: [session("a", .idle), session("b", .busy), session("c", .busy)],
                                  [session("a", .busy), session("b", .waiting), session("c", .idle)]),
                       [ClaudeLook.workingHue, ClaudeLook.finishedHue, ClaudeLook.needsYouHue])
        XCTAssertEqual(flurryHues(after: [session("a", .busy), session("b", .busy)], [session("a", .waiting), session("b", .idle)]),
                       [ClaudeLook.finishedHue, ClaudeLook.needsYouHue], "The amber is the newest")
    }

    /// A session beyond the six places starts work like any other, though
    /// the globe has no bead for it.
    func testASeventhSessionThatStartsWorkMakesAFlurry() {
        var mapper = ClaudeActivityMapper()
        let keys = (0..<7).map { "s\($0)" }
        _ = mapper.update(snapshot(keys.dropLast().map { session($0, .busy) } + [session("s6", .idle)]), now: start)
        let seventh = mapper.update(snapshot(keys.map { session($0, .busy) }), now: start + 10)
        XCTAssertEqual(seventh.contextItems, (1...6).map { bead("claude-\($0)") }, "Precondition: no bead for the seventh")
        XCTAssertEqual(seventh.flurries.map(\.hue), [ClaudeLook.workingHue])
    }

    /// A flurry is listed from its reading for its duration, and gone at the
    /// next reading after.
    func testAFlurryIsListedForItsDuration() {
        XCTAssertEqual(SnowGlobeFlurry.duration, 5)
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .idle)]), now: start)
        let begun = mapper.update(snapshot([session("a", .busy)]), now: start + 1)
        XCTAssertEqual(begun.flurries.count, 1)
        for second in 1...4 {
            let later = mapper.update(snapshot([session("a", .busy)]), now: start + 1 + Double(second))
            XCTAssertEqual(later.flurries, begun.flurries, "Gone after \(second) seconds")
        }
        let over = mapper.update(snapshot([session("a", .busy)]), now: start + 1 + SnowGlobeFlurry.duration)
        XCTAssertEqual(over.flurries, [], "Still listed after its duration")
    }

    /// Flurries are listed only while the globe is connected, as the
    /// particles are.
    func testASettledGlobeListsNoFlurry() {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .idle)]), now: start)
        XCTAssertEqual(mapper.update(snapshot([session("a", .busy)]), now: start + 1).flurries.count, 1)
        let gone = mapper.update(snapshot([]), now: start + 2)
        XCTAssertFalse(gone.connected, "Precondition: without a session the snow settles")
        XCTAssertEqual(gone.flurries, [])
    }

    /// A flurry's name is never a particle's or another flurry's while the
    /// app runs, across a stop and a start of the monitor too.
    func testNoFlurryHasTheNameOfAParticleOrOfAnotherFlurry() {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        var particles: Set<String> = [], flurries: [String] = [], listed: Set<String> = []
        func read(_ sessions: [ClaudeSession]) {
            source.send(snapshot(sessions))
            particles.formUnion(monitor.state.contextItems.map(\.id))
            // Those listed since the reading before.
            flurries += monitor.state.flurries.map(\.id).filter { !listed.contains($0) }
            listed = Set(monitor.state.flurries.map(\.id))
        }
        monitor.start()
        read([session("a", .idle), session("b", .idle)])
        read([session("a", .busy), session("b", .idle)])
        read([session("a", .waiting), session("b", .busy)])
        read([session("a", .busy), session("b", .idle)])
        monitor.stop()
        listed = []
        monitor.start()
        read([session("a", .idle), session("b", .idle)])
        read([session("a", .busy), session("b", .waiting)])
        XCTAssertGreaterThanOrEqual(flurries.count, 5, "Precondition: flurries on both sides of the stop")
        XCTAssertEqual(Set(flurries).count, flurries.count, "A flurry's name was given twice")
        XCTAssertTrue(particles.isDisjoint(with: flurries), "A flurry has a particle's name")
        XCTAssertTrue(flurries.allSatisfy { $0.hasPrefix("claude-") && $0.utf8.count <= GlobeMirrorState.maxNameLength })
    }

    /// The blue of a session starting work is deeper than the amber and the
    /// mint, which have the flurry's default.
    func testTheBlueFlurryIsDeeperThanTheAmberAndTheMint() {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .idle), session("b", .busy), session("c", .busy)]), now: start)
        let all = mapper.update(snapshot([session("a", .busy), session("b", .waiting), session("c", .idle)]), now: start + 1)
        XCTAssertEqual(all.flurries.map(\.hue), [ClaudeLook.workingHue, ClaudeLook.finishedHue, ClaudeLook.needsYouHue],
                       "Precondition: one flurry of each kind")
        XCTAssertEqual(all.flurries.map(\.saturation), [0.90, 0.6, 0.6])
        XCTAssertEqual(ClaudeLook.workingFlurrySaturation, 0.90)
        XCTAssertEqual(SnowGlobeFlurry.defaultSaturation, 0.6)
    }

    // MARK: The accent

    /// A reading with these sessions, `writing` transcripts being written
    /// and `helpers` of them sub-agents'.
    private func reading(_ sessions: [ClaudeSession], writing: Int, helpers: Int) -> ClaudeSnapshot {
        var reading = snapshot(sessions, writing: writing)
        reading.helpersWriting = helpers
        return reading
    }

    /// The accent is violet, and its share is that of the streams that are
    /// sub-agents.
    func testTheAccentIsTheShareOfTheStreamsThatAreSubAgents() {
        var mapper = ClaudeActivityMapper()
        let one = mapper.update(reading([session("a", .busy)], writing: 4, helpers: 3), now: start)
        XCTAssertEqual(one.streams, 4)
        XCTAssertEqual(one.helpers, 3)
        XCTAssertEqual(one.accent, SnowGlobeAccent(hue: ClaudeLook.helpersHue, share: 0.75))
        XCTAssertEqual(ClaudeLook.helpersHue, 0.76)

        let three = mapper.update(reading([session("a", .busy), session("b", .busy), session("c", .busy)],
                                          writing: 8, helpers: 5), now: start + 1)
        XCTAssertEqual(three.accent, SnowGlobeAccent(hue: ClaudeLook.helpersHue, share: 0.625))
        XCTAssertEqual(three.summary, "3 sessions, 3 working, 8 streams writing", "The summary line changed")

        // More sub-agents than streams cannot be: the share is at most 1.
        let over = mapper.update(reading([session("a", .busy)], writing: 2, helpers: 5), now: start + 2)
        XCTAssertEqual(over.helpers, 2)
        XCTAssertEqual(over.accent?.share, 1)
    }

    /// Only sub-agents' transcripts make the accent: a session working
    /// alone gives none, and neither does the transcript of a session that
    /// has just finished, still counted beside one that works.
    func testSessionsWorkingAloneGiveNoAccent() {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(reading([session("a", .busy), session("b", .busy)], writing: 2, helpers: 0), now: start)
        let finished = mapper.update(reading([session("a", .busy), session("b", .idle)], writing: 2, helpers: 0),
                                     now: start + 1)
        XCTAssertEqual(finished.finished, 1, "Precondition: a session has just finished")
        XCTAssertEqual(finished.streams, 2, "Precondition: its transcript still counts")
        XCTAssertNil(finished.accent, "A finished session's transcript was taken for a sub-agent's")
        XCTAssertNil(mapper.update(reading([session("a", .busy)], writing: 1, helpers: 0), now: start + 2).accent)
        XCTAssertNil(mapper.update(snapshot([session("a", .busy)]), now: start + 3).accent)
    }

    /// The accent is given only while the globe is connected: not without a
    /// session, not settled, not with Claude not found, and not before the
    /// first reading.
    func testThereIsNoAccentWhileTheGlobeIsNotConnected() {
        XCTAssertNil(ClaudeGlobeState.initial.accent)
        var mapper = ClaudeActivityMapper(settleAfter: 60)
        let alone = mapper.update(reading([], writing: 3, helpers: 3), now: start)
        XCTAssertFalse(alone.connected)
        XCTAssertNil(alone.accent, "Sub-agents' transcripts without a session gave an accent")

        XCTAssertNotNil(mapper.update(reading([session("a", .busy)], writing: 3, helpers: 2), now: start + 1).accent,
                        "Precondition: an accent while the session works")
        // The bead fades without finishing, so that nothing holds the globe up.
        _ = mapper.update(snapshot([session("a", .unknown(changedRecently: false))]), now: start + 2)
        let settled = mapper.update(snapshot([session("a", .idle)]), now: start + 70)
        XCTAssertFalse(settled.connected, "Precondition: settled")
        XCTAssertNil(settled.accent)

        XCTAssertNotNil(mapper.update(reading([session("a", .busy)], writing: 3, helpers: 2), now: start + 71).accent)
        XCTAssertNil(mapper.update(.notFound, now: start + 72).accent, "Claude not found, and an accent")
    }

    /// The log counts the sub-agents' streams.
    func testTheLogCountsTheSubAgents() throws {
        let log = try scratchFolder().appendingPathComponent("activity.log")
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source, logURL: log)
        monitor.start()
        source.send(reading([session("a", .busy)], writing: 4, helpers: 3))
        let entry = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: log)) as? [String: Any])
        XCTAssertEqual(entry["helpers"] as? Int, 3)
        XCTAssertEqual(entry["streams"] as? Int, 4)
    }

    // MARK: The monitor

    func testMonitorFollowsAFakeSourceAndLogsCountsOnly() throws {
        let source = FakeSource()
        let log = try scratchFolder().appendingPathComponent("activity.log")
        let monitor = ClaudeActivityMonitor(source: source, logURL: log)
        var clock = start
        monitor.now = { clock }
        source.send(snapshot([session("secret-session-id", .busy)]))
        XCTAssertEqual(monitor.state, .initial, "Nothing is applied before start()")
        monitor.start()
        XCTAssertTrue(source.running)
        source.send(snapshot([session("secret-session-id", .busy), session("other", .idle)], writing: 2))
        XCTAssertTrue(monitor.state.connected)
        XCTAssertEqual(monitor.state.summary, "2 sessions, 1 working, 2 streams writing")
        clock += 1
        source.send(snapshot([session("secret-session-id", .idle), session("other", .idle)]))
        XCTAssertEqual(monitor.state.finished, 1)
        monitor.stop()
        XCTAssertFalse(source.running)
        XCTAssertEqual(monitor.state, .initial)

        let text = try String(contentsOf: log, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertFalse(text.contains("secret-session-id"), "The log must not contain session ids")
        XCTAssertFalse(text.contains("/"), "The log must not contain paths")
        let first = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        XCTAssertEqual(first["sessions"] as? Int, 2)
        XCTAssertEqual(first["streams"] as? Int, 2)
        XCTAssertEqual(first["flurries"] as? Int, 0)
        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any])
        XCTAssertEqual(second["flurries"] as? Int, 1, "The log does not count the flurry of a session that finished")
    }

    /// The log is made anew when the monitor is made, and only a running
    /// monitor writes to it.
    func testTheLogIsMadeAnewAndWrittenOnlyWhileTheMonitorRuns() throws {
        let log = try scratchFolder().appendingPathComponent("activity.log")
        try Data("left from before\n".utf8).write(to: log)
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source, logURL: log)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "", "The log was not made anew")
        source.send(snapshot([session("a", .busy)]))
        monitor.start()
        source.send(snapshot([session("a", .busy)]))
        source.send(snapshot([session("a", .busy)]))
        monitor.stop()
        source.send(snapshot([session("a", .busy)]))
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2, "Only the readings taken in while running are logged")
    }

    /// Each line of the log is one reading's counts, under these names.
    func testTheLogsNames() throws {
        let log = try scratchFolder().appendingPathComponent("activity.log")
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source, logURL: log)
        monitor.start()
        source.send(snapshot([session("a", .busy)]))
        let entry = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: log)) as? [String: Any])
        XCTAssertEqual(Set(entry.keys), ["time", "found", "sessions", "working", "idle", "unknownStatusIgnored",
                                         "unreadable", "transcriptsWriting", "streams", "helpers", "finished", "needsYou",
                                         "connected", "activity", "contextItems", "flurries"])
    }

    /// A stopped monitor forgets what it showed and takes nothing more in.
    func testAStoppedMonitorShowsNothingAndTakesNothingIn() {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        monitor.start()
        source.send(snapshot([session("a", .waiting)]))
        XCTAssertEqual(monitor.state.contextItems.map(\.id), ["claude-1"])
        monitor.stop()
        XCTAssertEqual(monitor.state, .initial)
        source.send(snapshot([session("a", .waiting)]))
        XCTAssertEqual(monitor.state, .initial, "A stopped monitor took a reading in")
    }

    /// Stopping the monitor forgets what it saw, so switching back
    /// to Claude later shows no spurious waiting particle.
    func testStoppingForgetsThePastSoARestartShowsNoStaleParticle() {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        monitor.start()
        source.send(snapshot([session("a", .busy)]))
        monitor.stop()
        monitor.start()
        source.send(snapshot([session("a", .idle)]))
        XCTAssertEqual(monitor.state.finished, 0, "A session that went idle while stopped looked like it just finished")
        XCTAssertTrue(monitor.state.contextItems.isEmpty)
    }

    /// The particles' numbers go on across a stop and a start: a name is
    /// never given twice while the app runs.
    func testParticleNumbersGoOnAcrossAStopAndAStart() throws {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        monitor.start()
        source.send(snapshot([session("a", .waiting)]))
        XCTAssertEqual(monitor.state.contextItems.map(\.id), ["claude-1"])
        monitor.stop()
        monitor.start()
        source.send(snapshot([session("a", .waiting)]))
        let id = try XCTUnwrap(monitor.state.contextItems.first?.id)
        XCTAssertNotEqual(id, "claude-1", "A particle's name was given again after a restart")
    }

    /// Why the numbers must go on: the globe gives no particle to a pending
    /// item whose name is still on a particle breaking up. A prompt answered,
    /// following switched off and on, and the session asking again must still
    /// get its particle.
    func testAPromptAfterARestartGetsAParticleWhileTheOldOneBreaksUp() {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        var tracker = ContextParticles()
        monitor.start()
        source.send(snapshot([session("a", .waiting)]))
        tracker.reconcile(monitor.state.contextItems, now: 0)
        source.send(snapshot([session("a", .busy)]))   // answered: the particle breaks up
        tracker.reconcile(monitor.state.contextItems, now: 1)
        monitor.stop()
        tracker.reconcile(monitor.state.contextItems, now: 1.1)
        monitor.start()
        source.send(snapshot([session("a", .waiting)]))
        tracker.reconcile(monitor.state.contextItems, now: 1.2)
        for step in 1...240 {
            tracker.advance(dt: 1.0 / 60, now: 1.2 + Double(step) / 60, flowFullness: 0.4, rate: 1)
        }
        XCTAssertEqual(tracker.pendingCount, 1, "The new prompt got no particle")
    }

    // MARK: The summary line

    /// Until the first reading the line says it is looking for Claude.
    func testBeforeTheFirstReadingTheLineSaysItIsLookingForClaude() {
        XCTAssertEqual(ClaudeGlobeState.initial.summary, "Looking for Claude…")
        XCTAssertFalse(ClaudeGlobeState.initial.connected)
        XCTAssertEqual(ClaudeGlobeState.initial.contextItems, [])
    }

    /// "2 need you", while one keeps "1 needs you".
    func testSeveralSessionsNeedYouInPlainEnglish() {
        var mapper = ClaudeActivityMapper()
        let two = mapper.update(snapshot([session("a", .waiting), session("b", .waiting)]), now: start)
        XCTAssertEqual(two.summary, "2 sessions, 0 working, 2 need you")
        let one = mapper.update(snapshot([session("a", .waiting), session("b", .busy)]), now: start + 1)
        XCTAssertEqual(one.summary, "2 sessions, 1 working, 1 needs you")
    }

    /// While the transcript watcher cannot start, the summary says so in
    /// plain words.
    func testAFailedTranscriptWatchShowsInTheSummary() {
        var mapper = ClaudeActivityMapper()
        var failed = snapshot([session("a", .idle, changed: start)])
        failed.transcriptWatchFailed = true
        XCTAssertEqual(mapper.update(failed, now: start).summary,
                       "1 session, 0 working, not watching transcripts (retrying)")
        XCTAssertEqual(mapper.update(snapshot([session("a", .idle, changed: start)]), now: start + 1).summary,
                       "1 session, 0 working")
    }

    /// The particles carry Claude's name and a number, which is what the
    /// screen saver's mirror carries.
    func testTheParticlesAreNamedForClaude() {
        var mapper = ClaudeActivityMapper()
        _ = mapper.update(snapshot([session("a", .busy), session("b", .busy)]), now: start)
        let state = mapper.update(snapshot([session("a", .idle), session("b", .waiting)]), now: start + 1)
        XCTAssertEqual(state.contextItems.map(\.id), ["claude-2", "claude-1"])
        XCTAssertEqual(state.summary, "2 sessions, 0 working, 1 needs you, 1 finished")
        XCTAssertTrue(state.contextItems.allSatisfy { $0.id.utf8.count <= GlobeMirrorState.maxNameLength },
                      "A particle's name is too long to send to the screen saver")
    }
}
