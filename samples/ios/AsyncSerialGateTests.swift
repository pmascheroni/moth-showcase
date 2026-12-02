import XCTest

/// The gate every Screen Time stream is read behind: one body at a time, in
/// the order they asked, released whatever way the body ends, and a waiter
/// that is cancelled leaves the queue without ever running.
final class AsyncSerialGateTests: XCTestCase {

    /// What ran inside the gate, and how many at once.
    private actor Probe {
        private(set) var inside = 0
        private(set) var peak = 0
        private(set) var order: [Int] = []

        func enter(_ id: Int) {
            inside += 1
            peak = max(peak, inside)
            order.append(id)
        }

        func leave() { inside -= 1 }
    }

    /// A body that stays inside the gate until the test lets it go.
    private final class Hold {
        private let stream: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation

        init() {
            (stream, continuation) = AsyncStream<Void>.makeStream()
        }

        func wait() async {
            for await _ in stream { break }
        }

        func release() {
            continuation.yield()
            continuation.finish()
        }
    }

    /// Polls until `condition` holds; fails instead of hanging the suite.
    private func eventually(
        _ what: String, timeout: TimeInterval = 5, _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("timed out waiting for \(what)")
        return false
    }

    func testOnlyOneBodyIsEverInside() async {
        let gate = AsyncSerialGate()
        let probe = Probe()
        await withTaskGroup(of: Void.self) { group in
            for id in 0..<24 {
                group.addTask {
                    try? await gate.withTurn {
                        await probe.enter(id)
                        try? await Task.sleep(nanoseconds: 1_000_000)
                        await probe.leave()
                    }
                }
            }
        }
        let peak = await probe.peak
        let ran = await probe.order.count
        XCTAssertEqual(peak, 1, "two streams were open at once")
        XCTAssertEqual(ran, 24, "every caller got its turn")
        XCTAssertFalse(gate.isHeld)
        XCTAssertEqual(gate.waitingCount, 0)
    }

    func testWaitersGoInTheOrderTheyAsked() async throws {
        let gate = AsyncSerialGate()
        let probe = Probe()
        let hold = Hold()
        let holder = Task {
            try await gate.withTurn {
                await probe.enter(0)
                await hold.wait()
                await probe.leave()
            }
        }
        guard await eventually("the first caller to be inside", { await probe.order == [0] }) else {
            hold.release()
            return
        }
        var waiters: [Task<Void, Error>] = []
        for id in 1...5 {
            waiters.append(Task {
                try await gate.withTurn {
                    await probe.enter(id)
                    await probe.leave()
                }
            })
            // Each one is in the queue before the next asks, so the order
            // they asked in is known.
            guard await eventually("caller \(id) to be waiting", { gate.waitingCount == id }) else {
                hold.release()
                return
            }
        }
        hold.release()
        try await holder.value
        for waiter in waiters { try await waiter.value }
        let order = await probe.order
        let peak = await probe.peak
        XCTAssertEqual(order, [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(peak, 1)
    }

    func testABodyThatThrowsGivesTheTurnBack() async throws {
        struct Boom: Error {}
        let gate = AsyncSerialGate()
        do {
            try await gate.withTurn { throw Boom() }
            XCTFail("the body's error is the caller's")
        } catch is Boom {
        }
        XCTAssertFalse(gate.isHeld, "a failed stream must not shut the door on the next one")
        let value = try await gate.withTurn { 7 }
        XCTAssertEqual(value, 7)
    }

    /// SwiftUI cancels a view's task when the view goes away. A fetch that
    /// was still queued must leave the queue — not run later for nobody,
    /// and not hold up the one behind it.
    func testACancelledWaiterNeitherRunsNorBlocksTheNext() async throws {
        let gate = AsyncSerialGate()
        let probe = Probe()
        let hold = Hold()
        let holder = Task {
            try await gate.withTurn {
                await probe.enter(0)
                await hold.wait()
                await probe.leave()
            }
        }
        guard await eventually("the first caller to be inside", { await probe.order == [0] }) else {
            hold.release()
            return
        }
        let cancelled = Task {
            try await gate.withTurn {
                await probe.enter(1)
                await probe.leave()
            }
        }
        guard await eventually("the second caller to be waiting", { gate.waitingCount == 1 }) else {
            hold.release()
            return
        }
        let next = Task {
            try await gate.withTurn {
                await probe.enter(2)
                await probe.leave()
            }
        }
        guard await eventually("the third caller to be waiting", { gate.waitingCount == 2 }) else {
            hold.release()
            return
        }

        cancelled.cancel()
        // It is told at once, while the first caller is still inside.
        let outcome = await cancelled.result
        switch outcome {
        case .success: XCTFail("a cancelled waiter must not be let in")
        case .failure(let error): XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(gate.waitingCount, 1, "its place in the queue is gone")
        XCTAssertTrue(gate.isHeld)

        hold.release()
        try await holder.value
        try await next.value
        let order = await probe.order
        XCTAssertEqual(order, [0, 2])
        XCTAssertFalse(gate.isHeld)
    }

    func testATaskAlreadyCancelledIsNeverLetIn() async {
        let gate = AsyncSerialGate()
        let probe = Probe()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await gate.withTurn {
                await probe.enter(1)
                await probe.leave()
            }
        }
        let outcome = await task.result
        switch outcome {
        case .success: XCTFail("a cancelled task must not open a stream")
        case .failure(let error): XCTAssertTrue(error is CancellationError, "\(error)")
        }
        let order = await probe.order
        XCTAssertEqual(order, [])
        XCTAssertFalse(gate.isHeld)
    }

    /// The body itself being cancelled half way (a view closed while its
    /// stream was being read) still hands the turn on.
    func testABodyCancelledHalfWayGivesTheTurnBack() async throws {
        let gate = AsyncSerialGate()
        let probe = Probe()
        let inside = Task {
            try await gate.withTurn {
                await probe.enter(0)
                try await Task.sleep(nanoseconds: 60_000_000_000)
                await probe.leave()
            }
        }
        guard await eventually("the first caller to be inside", { await probe.order == [0] }) else {
            inside.cancel()
            return
        }
        let next = Task {
            try await gate.withTurn { await probe.enter(1) }
        }
        guard await eventually("the second caller to be waiting", { gate.waitingCount == 1 }) else {
            inside.cancel()
            return
        }
        inside.cancel()
        try await next.value
        let order = await probe.order
        XCTAssertEqual(order, [0, 1])
        XCTAssertFalse(gate.isHeld)
    }

    /// The history sync reads a month as several streams and takes a turn
    /// for each. The Dashboard's fetch for today, queued while one of them
    /// is being read, goes in as soon as that one ends — the sync's next
    /// stream waits behind it, it does not walk straight back in.
    func testACallerThatAsksAgainWaitsBehindWhoeverQueuedMeanwhile() async throws {
        let gate = AsyncSerialGate()
        let probe = Probe()
        let hold = Hold()
        let sync = Task {
            try await gate.withTurn {
                await probe.enter(0)
                await hold.wait()
                await probe.leave()
            }
            for chunk in [2, 3] {
                try await gate.withTurn {
                    await probe.enter(chunk)
                    await probe.leave()
                }
            }
        }
        guard await eventually("the sync's first stream to be open", { await probe.order == [0] }) else {
            hold.release()
            return
        }
        let dashboard = Task {
            try await gate.withTurn {
                await probe.enter(1)
                await probe.leave()
            }
        }
        guard await eventually("the Dashboard's fetch to be waiting", { gate.waitingCount == 1 }) else {
            hold.release()
            return
        }
        hold.release()
        try await sync.value
        try await dashboard.value
        let order = await probe.order
        let peak = await probe.peak
        XCTAssertEqual(order, [0, 1, 2, 3], "today's fetch waited for more than the one stream that was open")
        XCTAssertEqual(peak, 1)
        XCTAssertFalse(gate.isHeld)
    }

    // MARK: - The fetcher really uses it

    /// The gate only helps if every stream goes through it. Unit tests
    /// cannot compile the app target, so this reads the sources: Apple's
    /// stream is opened in exactly one place in the whole codebase, and
    /// that place is inside a turn on the fetcher's gate.
    func testEveryScreenTimeStreamIsOpenedInsideTheGate() throws {
        let root = RepoSources.root
        let opening = "DeviceActivityData.activityData("
        var sites: [(file: String, source: String)] = []
        var scanned = 0
        for folder in ["Moth", "Shared", "MothWidget", "DeviceActivityMonitor",
                       "DeviceActivityReport", "ShieldAction", "ShieldConfiguration"] {
            let directory = root.appendingPathComponent(folder, isDirectory: true)
            let enumerator = try XCTUnwrap(
                FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil),
                "no \(folder)/ beside Tests/ — is #filePath still the repo layout?"
            )
            for case let file as URL in enumerator where file.pathExtension == "swift" {
                scanned += 1
                let source = try String(contentsOf: file, encoding: .utf8)
                if source.contains(opening) { sites.append((file.lastPathComponent, source)) }
            }
        }
        XCTAssertGreaterThan(scanned, 100, "too few sources scanned — the check would pass vacuously")
        XCTAssertEqual(sites.map(\.file), ["ScreenTimeHistoryFetcher.swift"],
                       "a Screen Time stream is opened outside the fetcher, where nothing serialises it")

        let source = try XCTUnwrap(sites.first?.source)
        let pieces = source.components(separatedBy: opening)
        XCTAssertEqual(pieces.count, 2, "the fetcher opens streams in \(pieces.count - 1) places; one gated helper is the rule")
        let before = try XCTUnwrap(pieces.first)
        let turn = try XCTUnwrap(
            before.range(of: "streamGate.withTurn", options: .backwards),
            "the stream is opened without taking a turn on the gate"
        )
        if let function = before.range(of: "func ", options: .backwards) {
            XCTAssertTrue(function.lowerBound < turn.lowerBound,
                          "the turn belongs to an earlier function — this stream is opened outside it")
        }
    }
}
