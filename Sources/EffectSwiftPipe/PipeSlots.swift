public protocol PipeTrigger<Frame, Value>: Sendable {
    associatedtype Frame: PipeFrame
    associatedtype Value: Sendable

    var _pipeID: Int { get }
    var isEvent: Bool { get }

    func emitted(in frame: Frame) -> Value?
    func fires(before: Frame, frame: Frame) -> Bool
}

public protocol PipeTarget<Frame, Value>: Sendable {
    associatedtype Frame: PipeFrame
    associatedtype Value: Sendable

    var _pipeID: Int { get }
    var isCarry: Bool { get }

    func sending(_ value: Value, into frame: Frame) -> Frame?
}

@dynamicMemberLookup
public struct Slot<Frame: PipeFrame, Value: Equatable & Sendable>: PipeTarget, PipeTrigger {
    public let _pipeID: Int
    public var isCarry: Bool {
        false
    }

    public var isEvent: Bool {
        false
    }

    let path: WritableKeyPath<Frame, Value?> & Sendable

    public init(id: Int, path: WritableKeyPath<Frame, Value?> & Sendable) {
        self._pipeID = id
        self.path = path
    }

    public func emitted(in frame: Frame) -> Value? {
        frame[keyPath: path]
    }

    public func fires(before: Frame, frame: Frame) -> Bool {
        before[keyPath: path] != frame[keyPath: path]
    }

    public func sending(_ value: Value, into frame: Frame) -> Frame? {
        guard frame[keyPath: path] != .some(value) else { return nil }
        return frame.setting(path, to: value)
    }

    public subscript<Member>(dynamicMember field: KeyPath<Value, Member> & Sendable) -> PipePath<Frame, Member> {
        pipeField(path)[dynamicMember: field]
    }
}

public struct EventSlot<Frame: PipeFrame, Value: Sendable>: PipeTarget, PipeTrigger {
    public let _pipeID: Int
    public var isCarry: Bool {
        false
    }

    public var isEvent: Bool {
        true
    }

    let path: WritableKeyPath<Frame, Value?> & Sendable

    public init(id: Int, path: WritableKeyPath<Frame, Value?> & Sendable) {
        _pipeID = id
        self.path = path
    }

    public func emitted(in frame: Frame) -> Value? {
        frame[keyPath: path]
    }

    public func fires(before _: Frame, frame: Frame) -> Bool {
        frame[keyPath: path] != nil
    }

    public func sending(_ value: Value, into frame: Frame) -> Frame? {
        frame.setting(path, to: value)
    }
}

public struct CarrySlot<Frame: PipeFrame, Value: Sendable>: PipeTarget {
    public let _pipeID: Int
    public var isCarry: Bool {
        true
    }

    let path: WritableKeyPath<Frame, Value?> & Sendable

    public init(id: Int, path: WritableKeyPath<Frame, Value?> & Sendable) {
        _pipeID = id
        self.path = path
    }

    public func sending(_ value: Value, into frame: Frame) -> Frame? {
        frame.setting(path, to: value)
    }
}

public struct PairSlot<Frame: PipeFrame, Value: Equatable & Sendable>: PipeTrigger {
    public var _pipeID: Int {
        pulse._pipeID
    }

    public var isEvent: Bool {
        true
    }

    let history: WritableKeyPath<Frame, Value?> & Sendable
    let pulse: EventSlot<Frame, PipePair<Value>>

    public init(
        history: WritableKeyPath<Frame, Value?> & Sendable,
        id: Int,
        path: WritableKeyPath<Frame, PipePair<Value>?> & Sendable
    ) {
        self.history = history
        pulse = EventSlot(id: id, path: path)
    }

    public func emitted(in frame: Frame) -> PipePair<Value>? {
        pulse.emitted(in: frame)
    }

    public func fires(before: Frame, frame: Frame) -> Bool {
        pulse.fires(before: before, frame: frame)
    }
}
