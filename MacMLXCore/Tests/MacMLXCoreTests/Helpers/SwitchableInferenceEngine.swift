import Foundation
@testable import MacMLXCore

/// Two-stage `InferenceEngine` stub for B-029 lock-release tests.
/// The first `generate(_:)` returns a never-yielding stream (forces
/// the watchdog to fire and the FIFO lock to release). The second
/// and subsequent calls return a normal short stream, simulating a
/// recovered engine — so the test can assert the second request
/// actually reached the engine (proving the lock was released after
/// the first request's stall).
public actor SwitchableInferenceEngine: InferenceEngine {
    public let engineID: EngineID
    public private(set) var status: EngineStatus = .idle
    public private(set) var loadedModel: LocalModel?
    public let version = "switchable-stub-1"

    /// Bumped each time `generate` is called. Stream behaviour
    /// depends on this counter: 0 → hang, >0 → respond normally.
    private var callCount: Int = 0

    public init(engineID: EngineID = .mlxSwift) {
        self.engineID = engineID
    }

    public var observedCalls: Int {
        callCount
    }

    private func bumpAndRead() -> Int {
        let value = callCount
        callCount += 1
        return value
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

    public nonisolated func generate(
        _: GenerateRequest
    ) -> AsyncThrowingStream<GenerateChunk, Error> {
        AsyncThrowingStream { continuation in
            Task {
                let callIndex = await self.bumpAndRead()
                if callIndex == 0 {
                    // First call: park the continuation in a box and
                    // never finish. Replicates a B-029-style MLX stall.
                    let box = ContinuationBox(continuation: continuation)
                    continuation.onTermination = { _ in box.clear() }
                } else {
                    // Subsequent calls: normal short response.
                    continuation.yield(GenerateChunk(text: "recovered"))
                    continuation.yield(GenerateChunk(
                        text: "",
                        finishReason: .stop,
                        usage: TokenUsage(promptTokens: 1, completionTokens: 1)
                    ))
                    continuation.finish()
                }
            }
        }
    }

    public func healthCheck() async -> Bool {
        true
    }
}

/// Pins the continuation so the test's hang is genuine. Cleared via
/// `onTermination` when the watchdog or the consumer terminates the
/// stream.
private final class ContinuationBox: @unchecked Sendable {
    private var continuation: AsyncThrowingStream<GenerateChunk, Error>.Continuation?

    init(continuation: AsyncThrowingStream<GenerateChunk, Error>.Continuation) {
        self.continuation = continuation
    }

    func clear() {
        continuation = nil
    }
}
