import EffectSwift
import Synchronization

/// A thread-safe record of calls in arrival order.
public final class Recording<Value: Sendable>: Sendable {
    public var values: [Value] {
        storage.withLock { $0 }
    }

    private let storage = Mutex<[Value]>([])

    public init() {}

    public func record(_ value: Value) {
        storage.withLock { $0.append(value) }
    }
}

public extension RecordableLayer {
    static func recording(into recording: Recording<Call>) -> Self {
        Self.recording(recording.record)
    }
}
