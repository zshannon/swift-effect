@_spi(PipeRuntime) import EffectSwiftCore

public struct EffectStrategy<Value: Sendable>: Sendable {
    let key: (@Sendable (Value) -> any SendableHashable)?
    let replaces: Bool
    var serial = false

    public static var merge: Self {
        Self(key: nil, replaces: false)
    }

    /// Runs each trigger's effect after the previous one finishes, in trigger order.
    public static var serial: Self {
        Self(key: nil, replaces: false, serial: true)
    }

    public static var `switch`: Self {
        Self(key: nil, replaces: true)
    }

    public static func `switch`<Key: Hashable & Sendable>(by path: KeyPath<Value, Key> & Sendable) -> Self {
        Self(key: { EffectKey($0[keyPath: path]) }, replaces: true)
    }
}

public extension PipeRoot {
    func Effect<Trigger: PipeTrigger<Frame, Value>, Value>(
        on trigger: KeyPath<Signals, Trigger>,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        strategy: EffectStrategy<Value>,
        _ run: @escaping @MainActor @Sendable (Value, EffectSnapshot) async -> Void
    ) -> StageSpec<Frame> {
        return effect(on: Signals()[keyPath: trigger], reset: Signals()[keyPath: reset],
                      strategy: strategy)
        { value, turn, _ in
            await run(value, turn)
        }
    }

    func Effect<Trigger: PipeTrigger<Frame, Value>, Value>(
        on trigger: KeyPath<Signals, Trigger>,
        strategy: EffectStrategy<Value>,
        survives _: String,
        _ run: @escaping @MainActor @Sendable (Value, EffectSnapshot) async -> Void
    ) -> StageSpec<Frame> {
        return effect(on: Signals()[keyPath: trigger], reset: nil, strategy: strategy) { value, turn, _ in
            await run(value, turn)
        }
    }

    func Effect<Trigger: PipeTrigger<Frame, Value>, Value, Target: PipeTarget<Frame, Answer>, Answer>(
        on trigger: KeyPath<Signals, Trigger>,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        sends target: KeyPath<Inputs, Target>,
        strategy: EffectStrategy<Value>,
        _ run: @escaping @MainActor @Sendable (Value, EffectSnapshot) async -> Answer?
    ) -> StageSpec<Frame> {
        let target = Inputs()[keyPath: target]
        precondition(!target.isCarry, "Effect feedback must target an Input or Event.")
        return effect(on: Signals()[keyPath: trigger], reset: Signals()[keyPath: reset],
                      strategy: strategy)
        { value, turn, send in
            if let answer = await run(value, turn) {
                send(PipeCommand(target, answer))
            }
        }
    }

    func Effect<Trigger: PipeTrigger<Frame, Value>, Value, Target: PipeTarget<Frame, Answer>, Answer>(
        on trigger: KeyPath<Signals, Trigger>,
        sends target: KeyPath<Inputs, Target>,
        strategy: EffectStrategy<Value>,
        survives _: String,
        _ run: @escaping @MainActor @Sendable (Value, EffectSnapshot) async -> Answer?
    ) -> StageSpec<Frame> {
        let target = Inputs()[keyPath: target]
        precondition(!target.isCarry, "Effect feedback must target an Input or Event.")
        return effect(on: Signals()[keyPath: trigger], reset: nil, strategy: strategy) { value, turn, send in
            if let answer = await run(value, turn) {
                send(PipeCommand(target, answer))
            }
        }
    }

    func Effect<
        Trigger: PipeTrigger<Frame, Value>,
        Value,
        Target: PipeTarget<Frame, Answer>,
        Answer,
        Stream: AsyncSequence<Answer, Never> & Sendable
    >(
        on trigger: KeyPath<Signals, Trigger>,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        sends target: KeyPath<Inputs, Target>,
        strategy: EffectStrategy<Value>,
        _ run: @escaping @MainActor @Sendable (Value, EffectSnapshot) async -> Stream
    ) -> StageSpec<Frame> {
        let target = Inputs()[keyPath: target]
        precondition(!target.isCarry, "Effect feedback must target an Input or Event.")
        return effect(on: Signals()[keyPath: trigger], reset: Signals()[keyPath: reset],
                      strategy: strategy)
        { value, turn, send in
            let stream = await run(value, turn)
            guard !Task.isCancelled else { return }
            var iterator = stream.makeAsyncIterator()
            while !Task.isCancelled, let answer = await iterator.next(isolation: MainActor.shared) {
                guard !Task.isCancelled else { return }
                send(PipeCommand(target, answer))
            }
        }
    }

    func Effect<
        Trigger: PipeTrigger<Frame, Value>,
        Value,
        Target: PipeTarget<Frame, Answer>,
        Answer,
        Stream: AsyncSequence<Answer, Never> & Sendable
    >(
        on trigger: KeyPath<Signals, Trigger>,
        sends target: KeyPath<Inputs, Target>,
        strategy: EffectStrategy<Value>,
        survives _: String,
        _ run: @escaping @MainActor @Sendable (Value, EffectSnapshot) async -> Stream
    ) -> StageSpec<Frame> {
        let target = Inputs()[keyPath: target]
        precondition(!target.isCarry, "Effect feedback must target an Input or Event.")
        return effect(on: Signals()[keyPath: trigger], reset: nil, strategy: strategy) { value, turn, send in
            let stream = await run(value, turn)
            guard !Task.isCancelled else { return }
            var iterator = stream.makeAsyncIterator()
            while !Task.isCancelled, let answer = await iterator.next(isolation: MainActor.shared) {
                guard !Task.isCancelled else { return }
                send(PipeCommand(target, answer))
            }
        }
    }

    func Effect(
        on trigger: KeyPath<Signals, EventSlot<Frame, Void>>,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        strategy: EffectStrategy<Void>,
        _ run: @escaping @MainActor @Sendable (EffectSnapshot) async -> Void
    ) -> StageSpec<Frame> {
        Effect(on: trigger, reset: reset, strategy: strategy) { _, turn in await run(turn) }
    }

    func Effect(
        on trigger: KeyPath<Signals, EventSlot<Frame, Void>>,
        strategy: EffectStrategy<Void>,
        survives reason: String,
        _ run: @escaping @MainActor @Sendable (EffectSnapshot) async -> Void
    ) -> StageSpec<Frame> {
        Effect(on: trigger, strategy: strategy, survives: reason) { _, turn in await run(turn) }
    }

    func Effect<Target: PipeTarget<Frame, Answer>, Answer>(
        on trigger: KeyPath<Signals, EventSlot<Frame, Void>>,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        sends target: KeyPath<Inputs, Target>,
        strategy: EffectStrategy<Void>,
        _ run: @escaping @MainActor @Sendable (EffectSnapshot) async -> Answer?
    ) -> StageSpec<Frame> {
        Effect(on: trigger, reset: reset, sends: target, strategy: strategy) { _, turn in await run(turn) }
    }

    func Effect<Target: PipeTarget<Frame, Answer>, Answer>(
        on trigger: KeyPath<Signals, EventSlot<Frame, Void>>,
        sends target: KeyPath<Inputs, Target>,
        strategy: EffectStrategy<Void>,
        survives reason: String,
        _ run: @escaping @MainActor @Sendable (EffectSnapshot) async -> Answer?
    ) -> StageSpec<Frame> {
        Effect(on: trigger, sends: target, strategy: strategy, survives: reason) { _, turn in await run(turn) }
    }

    func Effect<Target: PipeTarget<Frame, Answer>, Answer, Stream: AsyncSequence<Answer, Never> & Sendable>(
        on trigger: KeyPath<Signals, EventSlot<Frame, Void>>,
        reset: KeyPath<Signals, EventSlot<Frame, Void>>,
        sends target: KeyPath<Inputs, Target>,
        strategy: EffectStrategy<Void>,
        _ run: @escaping @MainActor @Sendable (EffectSnapshot) async -> Stream
    ) -> StageSpec<Frame> {
        Effect(on: trigger, reset: reset, sends: target, strategy: strategy) { _, turn in await run(turn) }
    }

    func Effect<Target: PipeTarget<Frame, Answer>, Answer, Stream: AsyncSequence<Answer, Never> & Sendable>(
        on trigger: KeyPath<Signals, EventSlot<Frame, Void>>,
        sends target: KeyPath<Inputs, Target>,
        strategy: EffectStrategy<Void>,
        survives reason: String,
        _ run: @escaping @MainActor @Sendable (EffectSnapshot) async -> Stream
    ) -> StageSpec<Frame> {
        Effect(on: trigger, sends: target, strategy: strategy, survives: reason) { _, turn in await run(turn) }
    }

    private func effect<Trigger: PipeTrigger<Frame, Value>, Value>(
        on trigger: Trigger,
        reset: EventSlot<Frame, Void>?,
        strategy: EffectStrategy<Value>,
        _ run: @escaping @MainActor @Sendable (Value, EffectSnapshot, (PipeCommand<Frame>) -> Void) async -> Void
    ) -> StageSpec<Frame> {
        StageSpec(effect: EffectSink(dispatch: { dispatch in
            guard trigger.fires(before: dispatch.before, frame: dispatch.turn.frame),
                  let value = trigger.emitted(in: dispatch.turn.frame)
            else { return }
            let context = dispatch.context
            let feedback = dispatch.feedback
            let snapshot = EffectSnapshot(turn: dispatch.turn)
            dispatch.runner.start(
                domain: reset.map { .event($0._pipeID) } ?? .never,
                key: strategy.key?(value),
                replacing: strategy.replaces ? dispatch.slot : nil,
                serializing: strategy.serial ? dispatch.slot : nil
            ) { ticket in
                await EffectContext.$current.withValue(context) {
                    await run(value, snapshot) { feedback($0, ticket) }
                }
            }
        }, reset: reset))
    }
}
