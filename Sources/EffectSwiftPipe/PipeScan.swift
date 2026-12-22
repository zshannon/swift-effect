public extension PipeRoot {
    func Scan<State>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        initial: State,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        _ fold: @escaping @Sendable (State, Snapshot) -> State
    ) -> StageSpec<Frame> {
        scan(
            Signals()[keyPath: slot],
            emits: nil as EventSlot<Frame, Void>?,
            initial: initial,
            onReset: { _ in initial },
            reset: Signals()[keyPath: reset]
        ) { state, turn in
            (fold(state, turn), nil)
        }
    }

    func Scan<State>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        initial: State,
        onReset: @escaping @Sendable (State) -> State,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        _ fold: @escaping @Sendable (State, Snapshot) -> State
    ) -> StageSpec<Frame> {
        scan(
            Signals()[keyPath: slot],
            emits: nil as EventSlot<Frame, Void>?,
            initial: initial,
            onReset: onReset,
            reset: Signals()[keyPath: reset]
        ) { state, turn in
            (fold(state, turn), nil)
        }
    }

    func Scan<State>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        initial: State,
        survives _: String,
        _ fold: @escaping @Sendable (State, Snapshot) -> State
    ) -> StageSpec<Frame> {
        scan(
            Signals()[keyPath: slot],
            emits: nil as EventSlot<Frame, Void>?,
            initial: initial,
            onReset: nil,
            reset: nil
        ) { state, turn in
            (fold(state, turn), nil)
        }
    }

    func Scan<State, Raised: Sendable>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        emits: KeyPath<Signals, EventSlot<Frame, Raised>>,
        initial: State,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        _ fold: @escaping @Sendable (State, Snapshot) -> (State, Raised?)
    ) -> StageSpec<Frame> {
        scan(
            Signals()[keyPath: slot],
            emits: Signals()[keyPath: emits],
            initial: initial,
            onReset: { _ in initial },
            reset: Signals()[keyPath: reset],
            fold
        )
    }

    func Scan<State, Raised: Sendable>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        emits: KeyPath<Signals, EventSlot<Frame, Raised>>,
        initial: State,
        onReset: @escaping @Sendable (State) -> State,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        _ fold: @escaping @Sendable (State, Snapshot) -> (State, Raised?)
    ) -> StageSpec<Frame> {
        scan(
            Signals()[keyPath: slot],
            emits: Signals()[keyPath: emits],
            initial: initial,
            onReset: onReset,
            reset: Signals()[keyPath: reset],
            fold
        )
    }

    func Scan<State, Raised: Sendable>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        emits: KeyPath<Signals, EventSlot<Frame, Raised>>,
        initial: State,
        survives _: String,
        _ fold: @escaping @Sendable (State, Snapshot) -> (State, Raised?)
    ) -> StageSpec<Frame> {
        scan(
            Signals()[keyPath: slot],
            emits: Signals()[keyPath: emits],
            initial: initial,
            onReset: nil,
            reset: nil,
            fold
        )
    }

    func Scan<State>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        emits: KeyPath<Signals, EventSlot<Frame, Void>>,
        initial: State,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        _ fold: @escaping @Sendable (State, Snapshot) -> (State, Bool)
    ) -> StageSpec<Frame> {
        scan(
            Signals()[keyPath: slot],
            emits: Signals()[keyPath: emits],
            initial: initial,
            onReset: { _ in initial },
            reset: Signals()[keyPath: reset]
        ) { state, turn in
            let (next, fire) = fold(state, turn)
            return (next, fire ? () : nil)
        }
    }

    func Scan<State>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        emits: KeyPath<Signals, EventSlot<Frame, Void>>,
        initial: State,
        onReset: @escaping @Sendable (State) -> State,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        _ fold: @escaping @Sendable (State, Snapshot) -> (State, Bool)
    ) -> StageSpec<Frame> {
        scan(
            Signals()[keyPath: slot],
            emits: Signals()[keyPath: emits],
            initial: initial,
            onReset: onReset,
            reset: Signals()[keyPath: reset]
        ) { state, turn in
            let (next, fire) = fold(state, turn)
            return (next, fire ? () : nil)
        }
    }

    func Scan<State>(
        _ slot: KeyPath<Signals, Slot<Frame, State>>,
        _: State.Type,
        emits: KeyPath<Signals, EventSlot<Frame, Void>>,
        initial: State,
        survives _: String,
        _ fold: @escaping @Sendable (State, Snapshot) -> (State, Bool)
    ) -> StageSpec<Frame> {
        scan(Signals()[keyPath: slot], emits: Signals()[keyPath: emits], initial: initial, onReset: nil,
             reset: nil)
        { state, turn in
            let (next, fire) = fold(state, turn)
            return (next, fire ? () : nil)
        }
    }

    private func scan<State, Raised: Sendable>(
        _ slot: Slot<Frame, State>,
        emits: EventSlot<Frame, Raised>?,
        initial: State,
        onReset: (@Sendable (State) -> State)?,
        reset: EventSlot<Frame, Void>?,
        _ fold: @escaping @Sendable (State, Snapshot) -> (State, Raised?)
    ) -> StageSpec<Frame> {
        StageSpec(
            edges: Self.wiring.stages[slot._pipeID, default: []] + (reset.map { [.hear($0)] } ?? []),
            evaluate: { turn in
                let state = turn.frame[keyPath: slot.path] ?? initial
                if let onReset, reset?.emitted(in: turn.frame) != nil {
                    return turn.frame.setting(slot.path, to: onReset(state))
                }
                let (next, pulse) = fold(state, Snapshot(turn: turn))
                let frame = turn.frame.setting(slot.path, to: next)
                if let emits, let pulse {
                    return frame.setting(emits.path, to: pulse)
                }
                return frame
            },
            initialize: { $0.setting(slot.path, to: initial) },
            writes: [slot._pipeID] + (emits.map { [$0._pipeID] } ?? [])
        )
    }
}
