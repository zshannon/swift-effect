/// Mounts a pipe outside SwiftUI with an explicit set of service layers.
@MainActor
public func mountPipe<Root: PipeRoot>(
    _ root: Root,
    @LayerBuilder providing layers: () -> EffectContext = { EffectContext() }
) -> PipeRuntime<Root> {
    PipeRuntime(root, context: layers())
}

/// Reads a pipe's outputs and sends single inputs for as long as its view is mounted.
@MainActor
@dynamicMemberLookup
public struct PipeHandle<Pipe: PipeRoot> {
    private let outputs: Pipe.Outputs
    private weak var storage: PipeStorage<Pipe>?

    init(outputs: Pipe.Outputs, storage: PipeStorage<Pipe>) {
        self.outputs = outputs
        self.storage = storage
    }

    public subscript<Value: Equatable & Sendable>(dynamicMember output: KeyPath<Pipe.Outputs, Value>) -> Value {
        outputs[keyPath: output]
    }

    public func send(_ event: KeyPath<Pipe.Inputs, EventSlot<Pipe.Frame, Void>>) {
        storage?.runtime?.send(event)
    }

    public func send<Target: PipeTarget<Pipe.Frame, Value>, Value>(
        _ target: KeyPath<Pipe.Inputs, Target>,
        _ value: Value
    ) {
        storage?.runtime?.send(target, value)
    }
}
