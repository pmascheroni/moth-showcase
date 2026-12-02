import Foundation

/// One door for async work that must never overlap: whoever asks first goes
/// first, everyone else waits in the order they asked.
///
/// Built for Apple's Screen Time streams. Two of them read at once come back
/// empty now and then, and an empty read is not harmless: the Dashboard
/// blanked today, and the history sync uploaded the empty days over the
/// account's rows. Call sites used to keep apart by convention ("never
/// alongside the Dashboard's fetch"); the fetcher now takes a turn here
/// around every stream it opens, so no caller has to know about the others.
///
/// The turn is given back however the body ends — returning, throwing, or
/// cancelled half way. A caller cancelled while it waits leaves the queue
/// with `CancellationError` and never runs: SwiftUI cancels a view's task
/// when the view goes away, and the background refresh is cancelled when
/// iOS calls time, so a waiter must not sit in the queue for nobody.
///
/// Not reentrant: a body that asks for a turn on the same gate waits for
/// itself for good. Take the turn at the innermost level only.
final class AsyncSerialGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, Error>)] = []
    private var lastWaiterID: UInt64 = 0

    init() {}

    /// Whether a body is inside right now.
    var isHeld: Bool { lock.withLock { held } }
    /// How many callers are queued behind it.
    var waitingCount: Int { lock.withLock { waiters.count } }

    /// Runs `body` once every caller that asked earlier has finished.
    /// Throws `CancellationError`, without running it, if the task is
    /// cancelled before its turn comes.
    func withTurn<T>(_ body: () async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }
        return try await body()
    }

    private func acquire() async throws {
        let id: UInt64 = lock.withLock {
            lastWaiterID += 1
            return lastWaiterID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                // Checked under the lock: a cancellation that arrived before
                // this point found no waiter to remove, so it is honoured
                // here; one that arrives after finds the waiter below.
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if held {
                    waiters.append((id, continuation))
                    lock.unlock()
                } else {
                    held = true
                    lock.unlock()
                    continuation.resume()
                }
            }
        } onCancel: {
            lock.lock()
            guard let index = waiters.firstIndex(where: { $0.id == id }) else {
                // Not waiting: either not queued yet (the check above
                // catches it) or already handed the turn, which it gives
                // back like any other body.
                lock.unlock()
                return
            }
            let waiter = waiters.remove(at: index)
            lock.unlock()
            waiter.continuation.resume(throwing: CancellationError())
        }
    }

    /// Hands the turn to the caller that has waited longest, or opens the
    /// door when nobody waits.
    private func release() {
        lock.lock()
        guard !waiters.isEmpty else {
            held = false
            lock.unlock()
            return
        }
        let next = waiters.removeFirst()
        lock.unlock()
        next.continuation.resume()
    }
}
