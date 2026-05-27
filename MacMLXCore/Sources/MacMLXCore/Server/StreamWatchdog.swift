import Foundation

// MARK: - Stream watchdog (B-029)

//
// Wraps an `AsyncThrowingStream<Element, Error>` in a watchdog that
// throws `EngineError.stalled` if no element arrives within a
// configurable timeout. The mechanism this serves is the lock-release
// chain in `HummingbirdServer`: every generation call site uses
// `defer { Task { … releaseGenerationLock() } }`, which only fires when
// the enclosing handler exits. If the underlying MLX stream never
// terminates (the peer-review-identified amplifier in B-029), the
// `defer` never fires and the FIFO lock holds forever. By making the
// watchdog throw, the handler's `for try await chunk in stream` exits,
// the defer runs, the lock releases, the next queued request proceeds.
//
// Design notes:
//
// - `AsyncThrowingStream.Iterator` is **not** `Sendable` under Swift 6
//   strict concurrency, so we cannot race a single iterator's
//   `next()` against a sleep across `Task` boundaries. Instead we
//   spawn a producer task that drives the source iterator inline and
//   reports each element through the helper's own continuation, plus
//   a watchdog task that polls a `LastTick` actor for staleness.
// - The helper returns a new `AsyncThrowingStream` so call-site code
//   (with all its local mutable state — `chunkCount`, `fullText`,
//   `promptTokens`, `writer`, …) stays unchanged: just one line
//   wrapping the source stream before the iteration.
// - On `onTermination` (the consumer broke the loop, or the response
//   body closure threw), we cancel the producer task. Cancellation
//   propagates into the inner `for try await item in source`, which
//   throws `CancellationError`, which our error handling drops
//   silently because the consumer has already stopped caring.

/// Holds the timestamp of the most recent element emitted by the source
/// stream so the watchdog task can poll for staleness without racing
/// the producer task.
private actor LastTick {
    private var lastTick: ContinuousClock.Instant

    init(now: ContinuousClock.Instant) {
        lastTick = now
    }

    func bump(now: ContinuousClock.Instant) {
        lastTick = now
    }

    /// Returns the wall-clock interval since the last `bump(now:)`,
    /// measured against the supplied clock reference. Using
    /// `ContinuousClock` avoids both wall-clock jumps (NTP) and
    /// suspension freezes (sleep mode).
    func elapsed(since now: ContinuousClock.Instant) -> Duration {
        return now - lastTick
    }
}

/// Wrap `source` so that if it goes more than `timeout` without
/// emitting an element, the returned stream throws
/// `EngineError.stalled(timeoutSeconds: timeout.seconds)`.
///
/// - Parameters:
///   - source: The upstream `AsyncThrowingStream` to monitor. Must
///     have `Sendable` elements (true for `GenerateChunk`).
///   - timeout: Maximum allowed inter-element gap. Defaults to
///     `Duration.seconds(30)` per peer-review recommendation.
///   - pollInterval: How often the watchdog wakes to check staleness.
///     Defaults to `timeout / 4`, clamped to a minimum of 50 ms so
///     short test timeouts don't busy-loop.
func streamWithWatchdog<Element: Sendable>(
    _ source: AsyncThrowingStream<Element, Error>,
    timeout: Duration,
    pollInterval: Duration? = nil
) -> AsyncThrowingStream<Element, Error> {
    let effectivePoll: Duration = {
        if let pollInterval { return pollInterval }
        let quarter = timeout / 4
        let floor: Duration = .milliseconds(50)
        return quarter < floor ? floor : quarter
    }()

    return AsyncThrowingStream<Element, Error> { continuation in
        let clock = ContinuousClock()
        let last = LastTick(now: clock.now)

        let producer = Task {
            do {
                for try await item in source {
                    await last.bump(now: clock.now)
                    continuation.yield(item)
                }
                continuation.finish()
            } catch is CancellationError {
                // Watchdog or consumer cancelled us — they've already
                // finished the continuation with the right error.
            } catch {
                continuation.finish(throwing: error)
            }
        }

        let watchdog = Task {
            let timeoutDouble = timeout.seconds
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: effectivePoll)
                } catch {
                    return
                }
                let elapsed = await last.elapsed(since: clock.now)
                if elapsed >= timeout {
                    continuation.finish(
                        throwing: EngineError.stalled(timeoutSeconds: timeoutDouble)
                    )
                    producer.cancel()
                    return
                }
            }
        }

        continuation.onTermination = { _ in
            producer.cancel()
            watchdog.cancel()
        }
    }
}

// `Duration.seconds` (the Double helper) lives in LockWaiter.swift.
// Used here too for `EngineError.stalled(timeoutSeconds:)`.
