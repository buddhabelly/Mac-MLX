import Foundation
@testable import MacMLXCore

/// `InferenceEngine` stub that simulates the B-029 stall pattern:
/// `generate` returns an `AsyncThrowingStream` that never yields
/// any chunks and never finishes. Used to verify that the stream
/// watchdog times out the iteration and that the generation lock
/// releases cleanly so a subsequent request can proceed.
///
/// Constructed with an `id` so multi-server tests can keep their
/// engines straight in logs / debugging.
public actor HangingInferenceEngine: InferenceEngine {
    public let engineID: EngineID
    public private(set) var status: EngineStatus = .idle
    public private(set) var loadedModel: LocalModel?
    public let version = "hanging-stub-1"

    public init(engineID: EngineID = .mlxSwift) {
        self.engineID = engineID
    }

    public func load(_ model: LocalModel) async throws {
        status = .loading(model: model.id)
        loadedModel = model
        status = .ready(model: model.id)
    }

    public func unload() async throws {
        loadedModel = nil
        status = .idle
    }

    /// Returns a stream that never produces output. The continuation
    /// is captured (not finished) so the consumer's
    /// `for try await chunk in stream` blocks indefinitely until
    /// either the watchdog throws or the stream is cancelled.
    public nonisolated func generate(
        _: GenerateRequest
    ) -> AsyncThrowingStream<GenerateChunk, Error> {
        AsyncThrowingStream { continuation in
            // Hold the continuation alive by stashing it in a long-lived
            // reference. If we drop it, `AsyncThrowingStream` finishes
            // the stream on dealloc, defeating the test.
            let box = ContinuationBox(continuation: continuation)
            continuation.onTermination = { _ in
                box.clear()
            }
        }
    }

    public func healthCheck() async -> Bool {
        true
    }
}

/// Holds the continuation alive so the test's hang is genuine.
/// Cleared via `onTermination` when the consumer (or the watchdog)
/// finishes the stream, which releases the producer reference.
private final class ContinuationBox: @unchecked Sendable {
    /// `@unchecked Sendable`: `AsyncThrowingStream.Continuation` is
    /// documented as safe to use from any concurrency context (it's
    /// an isolation-free handoff queue), but its declared
    /// `Sendable` conformance changes across SDK versions. We pin it
    /// here so the test stub builds on every supported toolchain.
    private var continuation: AsyncThrowingStream<GenerateChunk, Error>.Continuation?

    init(continuation: AsyncThrowingStream<GenerateChunk, Error>.Continuation) {
        self.continuation = continuation
    }

    func clear() {
        continuation = nil
    }
}
