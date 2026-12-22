@dynamicMemberLookup
public struct PipePath<Root: PipeFrame, Value>: Sendable {
    let read: @Sendable (Root) -> Value?

    public subscript<Member>(dynamicMember field: KeyPath<Value, Member> & Sendable) -> PipePath<Root, Member> {
        PipePath<Root, Member> { root in read(root).map { $0[keyPath: field] } }
    }

    @_disfavoredOverload
    public subscript(dynamicMember _: String) -> PipePath<Root, PipeUnknown> {
        PipePath<Root, PipeUnknown> { _ in PipeUnknown() }
    }
}

public struct PipeUnknown: Equatable, Sendable {
    /// An uncomparable projection must wake on every update to its source.
    public static func == (_: Self, _: Self) -> Bool {
        false
    }
}

public func pipeField<Root: PipeFrame, Value>(
    _ path: KeyPath<Root, Value?> & Sendable
) -> PipePath<Root, Value> {
    PipePath { $0[keyPath: path] }
}
