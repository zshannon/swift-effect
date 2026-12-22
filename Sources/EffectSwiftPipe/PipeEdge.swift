public struct PipeEdge<Frame: PipeFrame>: Sendable {
    let isDelay: Bool
    let source: Int
    let wakes: @Sendable (Frame, Frame) -> Bool

    public static func delay(_ source: Int) -> Self {
        Self(isDelay: true, source: source) { _, _ in false }
    }

    public static func hear<Trigger: PipeTrigger<Frame, Value>, Value>(_ trigger: Trigger) -> Self {
        Self(isDelay: false, source: trigger._pipeID) { before, frame in trigger.fires(before: before, frame: frame) }
    }

    public static func read<Value: Equatable>(_ id: Int, _ path: PipePath<Frame, Value>) -> Self {
        Self(isDelay: false, source: id) { before, frame in path.read(before) != path.read(frame) }
    }

    public static func sample(_ id: Int) -> Self {
        Self(isDelay: false, source: id) { _, _ in false }
    }
}
