import Foundation

/// Failures originating inside an `InferenceEngine` implementation.
public enum EngineError: LocalizedError, Equatable, Sendable {
    case modelNotLoaded
    case modelNotFound(String)
    case engineNotReady
    case generationInProgress
    case modelLoadFailed(reason: String)
    case adapterApplyFailed(reason: String)
    case unsupportedOperation(String)
    /// Generation stream produced no tokens within the watchdog window —
    /// the server cancels the stream and surfaces this so the request
    /// can fail cleanly instead of hanging forever. See B-029.
    case stalled(timeoutSeconds: Double)
    /// A request waited for the server-wide generation lock past the
    /// configured timeout. Returned to queued clients as 503 so a stuck
    /// holder cannot block the queue indefinitely. See B-029.
    case acquireTimeout(timeoutSeconds: Double)

    public var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            return "No model is currently loaded."
        case let .modelNotFound(id):
            return "Model not found: \(id)."
        case .engineNotReady:
            return "Engine is not ready. Wait for the current operation to finish."
        case .generationInProgress:
            return "A generation is already in progress on this engine."
        case let .modelLoadFailed(reason):
            return "Model failed to load: \(reason)"
        case let .adapterApplyFailed(reason):
            return "LoRA adapter failed to apply: \(reason)"
        case let .unsupportedOperation(op):
            return "Operation not supported by this engine: \(op)."
        case let .stalled(timeoutSeconds):
            return "Generation stalled — no tokens received within \(timeoutSeconds)s."
        case let .acquireTimeout(timeoutSeconds):
            return "Server is busy — could not acquire the generation lock within \(timeoutSeconds)s."
        }
    }
}
