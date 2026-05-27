import Foundation
@testable import MacMLXCore
import Testing

// MARK: - StreamWatchdog tests (B-029)

//
// Direct unit tests for `streamWithWatchdog(_:timeout:pollInterval:)`.
// HTTP-layer integration of the watchdog lives in
// HummingbirdServerTests under the B-029 region.

@Suite("StreamWatchdog (B-029)")
struct StreamWatchdogTests {
    /// A stream that yields elements normally passes through unchanged
    /// and the watchdog does not fire.
    @Test
    func passesThroughNormalStreamUntilFinish() async throws {
        let source = AsyncThrowingStream<Int, Error> { continuation in
            continuation.yield(1)
            continuation.yield(2)
            continuation.yield(3)
            continuation.finish()
        }

        let watched = streamWithWatchdog(
            source,
            timeout: .milliseconds(500),
            pollInterval: .milliseconds(20)
        )

        var collected: [Int] = []
        for try await item in watched {
            collected.append(item)
        }
        #expect(collected == [1, 2, 3])
    }

    /// A stream that never yields and never finishes is terminated by
    /// the watchdog with `EngineError.stalled`.
    @Test
    func stalledStreamThrowsEngineErrorStalled() async throws {
        // Captured but never released — the source stream will hang
        // forever without the watchdog.
        let source = AsyncThrowingStream<Int, Error> { continuation in
            // Park the continuation by retaining it in a holder. We
            // deliberately never call .yield or .finish.
            let box = ContinuationHolder(continuation: continuation)
            continuation.onTermination = { _ in box.clear() }
        }

        let watched = streamWithWatchdog(
            source,
            timeout: .milliseconds(150),
            pollInterval: .milliseconds(20)
        )

        let start = ContinuousClock.now
        var caughtError: Error?
        do {
            for try await _ in watched {
                Issue.record("watchdog should have stopped the stream before any element arrived")
            }
        } catch {
            caughtError = error
        }
        let elapsed = ContinuousClock.now - start

        // Reasonable upper bound — the watchdog should fire well
        // within ~5x the timeout even on a contended CI machine.
        #expect(elapsed < .milliseconds(2000), "watchdog took too long to fire")

        let engineError = try #require(caughtError as? EngineError)
        if case .stalled = engineError {
            // expected
        } else {
            Issue.record("expected EngineError.stalled, got \(engineError)")
        }
    }

    /// A stream that yields slowly but within the timeout window does
    /// NOT trigger the watchdog: the per-chunk gap is what matters,
    /// not total elapsed time.
    @Test
    func slowButProgressingStreamSurvives() async throws {
        let source = AsyncThrowingStream<Int, Error> { continuation in
            Task {
                for value in 0 ..< 5 {
                    try? await Task.sleep(for: .milliseconds(40))
                    continuation.yield(value)
                }
                continuation.finish()
            }
        }

        let watched = streamWithWatchdog(
            source,
            timeout: .milliseconds(250),
            pollInterval: .milliseconds(20)
        )

        var collected: [Int] = []
        for try await item in watched {
            collected.append(item)
        }
        #expect(collected == [0, 1, 2, 3, 4])
    }
}

// MARK: - Continuation holder

/// Local helper that pins an `AsyncThrowingStream.Continuation` alive
/// so the source stream genuinely hangs (no auto-finish on dealloc).
private final class ContinuationHolder: @unchecked Sendable {
    private var continuation: AsyncThrowingStream<Int, Error>.Continuation?

    init(continuation: AsyncThrowingStream<Int, Error>.Continuation) {
        self.continuation = continuation
    }

    func clear() {
        continuation = nil
    }
}
