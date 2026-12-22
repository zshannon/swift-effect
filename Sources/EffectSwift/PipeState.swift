import SwiftUI

/// Mounts a pipe for the view's SwiftUI identity.
@MainActor
@propertyWrapper
public struct PipeState<Pipe: PipeRoot>: @preconcurrency DynamicProperty {
    @Environment(\.effectContext) private var context
    @StateObject private var storage: PipeStorage<Pipe>

    public var wrappedValue: PipeHandle<Pipe> {
        guard let runtime = storage.runtime else {
            preconditionFailure("Read @PipeState after SwiftUI updates the view's dynamic properties.")
        }
        return PipeHandle(outputs: runtime.outputs, storage: storage)
    }

    public init(_ type: Pipe.Type) where Pipe: DefaultPipe {
        self.init(type.init())
    }

    public init(_ pipe: @autoclosure @escaping () -> Pipe) {
        _storage = StateObject(wrappedValue: PipeStorage(makePipe: pipe))
    }

    public func update() {
        storage.update(context: context)
    }
}

/// Holds the runtime for one view identity. Outputs supply their own observation.
@MainActor
final class PipeStorage<Pipe: PipeRoot>: ObservableObject {
    private(set) var runtime: PipeRuntime<Pipe>?

    private var makePipe: (() -> Pipe)?

    init(makePipe: @escaping () -> Pipe) {
        self.makePipe = makePipe
    }

    func update(context: EffectContext) {
        if let runtime {
            runtime.context = context
        } else if let makePipe {
            self.makePipe = nil
            runtime = PipeRuntime(makePipe(), context: context)
        }
    }
}
