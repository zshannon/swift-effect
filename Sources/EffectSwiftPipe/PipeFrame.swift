public protocol PipeFrame: Sendable {
    init()

    mutating func clearEvents()
}

public struct PipePair<Value: Equatable & Sendable>: Equatable, Sendable {
    public let current: Value
    public let previous: Value

    public init(current: Value, previous: Value) {
        self.current = current
        self.previous = previous
    }
}

extension PipeFrame {
    func setting<Value>(_ path: WritableKeyPath<Self, Value>, to value: Value) -> Self {
        var copy = self
        copy[keyPath: path] = value
        return copy
    }
}
