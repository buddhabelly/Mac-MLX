import Foundation

// MARK: - LockWaiter (B-029)

//
// Backs `HummingbirdServer.generationWaiters` with a one-shot
// "wake-up vs timeout vs cancel" race. The previous implementation
// stored bare `CheckedContinuation<Void, Never>` values directly,
// which had two defects flagged in B-029 / the peer review:
//
// 1. No timeout — a waiter could park forever behind a stuck holder.
// 2. Not cancellation-aware — a cancelled client left a phantom
//    continuation that release would eventually pop and resume against
//    a dead Task, inflating the apparent queue depth.
//
// `LockWaiter` solves both by gating the continuation with a `claimed`
// flag: whichever code path (wake / timeout / cancel) flips the flag
// first owns the resume. Other paths see `claimed == true` and bail
// silently. The continuation is therefore resumed exactly once.

/// One-shot waiter for the server-wide generation lock. Used by
/// `HummingbirdServer.acquireGenerationLock` to park a request on the
/// FIFO with a bounded wait.
actor LockWaiter {
    private var continuation: CheckedContinuation<Void, Error>?
    private var claimed: Bool = false
    /// Reason the waiter was resolved, for debugging. Not surfaced to
    /// the caller — they get `Void` on success or the thrown
    /// `EngineError.acquireTimeout` / `CancellationError` on failure.
    private var disposition: Disposition = .pending

    enum Disposition {
        case pending
        case woken
        case timedOut
        case cancelled
    }

    /// Park the calling task until one of `tryWake`, `timeOut`, or
    /// `cancel` claims this waiter. Throws on timeout / cancel.
    func wait() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            // If a race already claimed us before the continuation
            // was installed (e.g. an aggressive timeout in tests),
            // resume immediately with the stored disposition.
            if claimed {
                switch disposition {
                case .woken:
                    cont.resume()
                case .timedOut:
                    cont.resume(throwing: EngineError.acquireTimeout(timeoutSeconds: 0))
                case .cancelled, .pending:
                    cont.resume(throwing: CancellationError())
                }
                return
            }
            self.continuation = cont
        }
    }

    /// Called by `releaseGenerationLock` to pick the next FIFO waiter.
    /// Returns `true` if this waiter took the wake-up, `false` if it
    /// had already timed out / cancelled — in which case the caller
    /// should keep walking the FIFO.
    func tryWake() -> Bool {
        guard !claimed else { return false }
        claimed = true
        disposition = .woken
        continuation?.resume()
        continuation = nil
        return true
    }

    /// Called by the timeout race in `acquireGenerationLock`. Resumes
    /// the parked task with `EngineError.acquireTimeout` if this
    /// waiter hadn't already been woken or cancelled.
    func timeOut(after duration: Duration) {
        guard !claimed else { return }
        claimed = true
        disposition = .timedOut
        continuation?.resume(
            throwing: EngineError.acquireTimeout(
                timeoutSeconds: duration.seconds
            )
        )
        continuation = nil
    }

    /// Called by the cancellation handler. Resumes with
    /// `CancellationError` so the caller's `await` exits and the
    /// server doesn't proceed to acquire-on-a-cancelled-task.
    func cancel() {
        guard !claimed else { return }
        claimed = true
        disposition = .cancelled
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }
}

// MARK: - Duration → seconds

extension Duration {
    /// Floating-point seconds. Internal helper so the
    /// `EngineError.acquireTimeout(timeoutSeconds:)` value is
    /// human-readable in logs and errors.
    var seconds: Double {
        let (secs, attoseconds) = components
        return Double(secs) + Double(attoseconds) / 1.0e18
    }
}
