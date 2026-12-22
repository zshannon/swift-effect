import SwiftUI

public extension PipeRoot {
    func Input<Value>(
        _ slot: KeyPath<Signals, Slot<Frame, Value>>,
        _: Value.Type,
        initial: Value
    ) -> StageSpec<Frame> {
        let slot = Signals()[keyPath: slot]
        return StageSpec(initialize: { $0.setting(slot.path, to: initial) }, writes: [slot._pipeID])
    }

    func Event(_ slot: KeyPath<Signals, EventSlot<Frame, Void>>) -> StageSpec<Frame> {
        Event(slot, Void.self)
    }

    func Event<Value>(
        _: KeyPath<Signals, EventSlot<Frame, Value>>,
        _: Value.Type
    ) -> StageSpec<Frame> {
        StageSpec()
    }

    func Event(
        _ slot: KeyPath<Signals, EventSlot<Frame, Void>>,
        _ fire: @escaping @Sendable (Snapshot) -> Bool
    ) -> StageSpec<Frame> {
        Event(slot, Void.self) { fire($0) ? () : nil }
    }

    func Event<Value>(
        _ slot: KeyPath<Signals, EventSlot<Frame, Value>>,
        _: Value.Type,
        _ fire: @escaping @Sendable (Snapshot) -> Value?
    ) -> StageSpec<Frame> {
        let slot = Signals()[keyPath: slot]
        return StageSpec(
            edges: Self.wiring.stages[slot._pipeID, default: []],
            evaluate: { turn in turn.frame.setting(slot.path, to: fire(Snapshot(turn: turn))) },
            writes: [slot._pipeID]
        )
    }

    func Carry<Value>(
        _: KeyPath<Signals, CarrySlot<Frame, Value>>,
        _: Value.Type
    ) -> StageSpec<Frame> {
        StageSpec()
    }

    func Delay<Value>(
        _ slot: KeyPath<Signals, Slot<Frame, Value>>,
        _: Value.Type,
        initial: Value,
        of source: KeyPath<Signals, Slot<Frame, Value>>
    ) -> StageSpec<Frame> {
        delay(Signals()[keyPath: slot], initial: initial, source: pipeField(Signals()[keyPath: source].path))
    }

    func Delay<Value>(
        _ slot: KeyPath<Signals, Slot<Frame, Value>>,
        _: Value.Type,
        initial: Value,
        of source: KeyPath<Signals, PipePath<Frame, Value>>
    ) -> StageSpec<Frame> {
        delay(Signals()[keyPath: slot], initial: initial, source: Signals()[keyPath: source])
    }

    func Pairwise<Source: PipeTrigger<Frame, Value>, Value>(
        _ slot: KeyPath<Signals, PairSlot<Frame, Value>>,
        of source: KeyPath<Signals, Source>,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>? = nil
    ) -> StageSpec<Frame> {
        pairwise(
            Signals()[keyPath: slot],
            initial: nil,
            reset: reset.map { Signals()[keyPath: $0] },
            source: Signals()[keyPath: source]
        )
    }

    func Pairwise<Value>(
        _ slot: KeyPath<Signals, PairSlot<Frame, Value>>,
        initial: Value,
        of source: KeyPath<Signals, EventSlot<Frame, Value>>,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>? = nil
    ) -> StageSpec<Frame> {
        pairwise(
            Signals()[keyPath: slot],
            initial: initial,
            reset: reset.map { Signals()[keyPath: $0] },
            source: Signals()[keyPath: source]
        )
    }

    func Map<Value>(
        _ slot: KeyPath<Signals, Slot<Frame, Value>>,
        _ type: Value.Type,
        _ value: @escaping @Sendable (Snapshot) -> Value
    ) -> StageSpec<Frame> {
        Output(slot, type, value)
    }

    func Output<Value>(
        _ slot: KeyPath<Signals, Slot<Frame, Value>>,
        _: Value.Type,
        animation: (@Sendable (Snapshot) -> Animation?)? = nil,
        _ value: @escaping @Sendable (Snapshot) -> Value
    ) -> StageSpec<Frame> {
        let slot = Signals()[keyPath: slot]
        return StageSpec(
            edges: Self.wiring.stages[slot._pipeID, default: []],
            evaluate: { turn in turn.frame.setting(slot.path, to: value(Snapshot(turn: turn))) },
            mount: true,
            outputAnimation: animation.map { animation in
                { frame, turn in
                    guard slot.fires(before: turn.frame, frame: frame) else { return nil }
                    return animation(Snapshot(turn: turn))
                }
            },
            writes: [slot._pipeID]
        )
    }

    func Loop<Target: PipeTarget<Frame, Value>, Value>(
        _ target: KeyPath<Inputs, Target>,
        _ command: @escaping @Sendable (Snapshot) -> Value?
    ) -> StageSpec<Frame> {
        let target = Inputs()[keyPath: target]
        return StageSpec(edges: Self.wiring.loops[target._pipeID, default: []], loop: { turn in
            command(Snapshot(turn: turn)).map { PipeCommand(target, $0) }
        })
    }

    func Loop(
        _ target: KeyPath<Inputs, EventSlot<Frame, Void>>,
        _ command: @escaping @Sendable (Snapshot) -> Bool
    ) -> StageSpec<Frame> {
        Loop(target) { command($0) ? () : nil }
    }

    private func delay<Value>(
        _ slot: Slot<Frame, Value>,
        initial: Value,
        source: PipePath<Frame, Value>
    ) -> StageSpec<Frame> {
        StageSpec(
            capture: { frame in frame.setting(slot.path, to: source.read(frame)) },
            edges: Self.wiring.stages[slot._pipeID, default: []],
            initialize: { $0.setting(slot.path, to: initial) },
            writes: [slot._pipeID]
        )
    }

    private func pairwise<Source: PipeTrigger<Frame, Value>, Value>(
        _ slot: PairSlot<Frame, Value>,
        initial: Value?,
        reset: EventSlot<Frame, Void>?,
        source: Source
    ) -> StageSpec<Frame> {
        StageSpec(
            edges: [.hear(source)] + (reset.map { [.hear($0)] } ?? []),
            evaluate: { turn in
                let current = source.emitted(in: turn.frame)
                if turn.number == 0 {
                    return turn.frame.setting(slot.history, to: source.isEvent ? initial : current)
                }
                if reset?.emitted(in: turn.frame) != nil {
                    return turn.frame.setting(slot.history, to: source.isEvent ? nil : current)
                }
                guard let current else { return turn.frame }
                let previous = turn.frame[keyPath: slot.history]
                let frame = turn.frame.setting(slot.history, to: current)
                return previous
                    .map { frame.setting(slot.pulse.path, to: PipePair(current: current, previous: $0)) } ?? frame
            },
            mount: true,
            writes: [slot._pipeID]
        )
    }
}
