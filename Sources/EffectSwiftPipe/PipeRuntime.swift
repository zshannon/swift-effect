import DequeModule
@_spi(PipeRuntime) import EffectSwiftCore
import SwiftUI

struct PipeCommand<Frame: PipeFrame>: Sendable {
    let apply: @Sendable (Frame) -> Frame?
    let isCarry: Bool

    init<Target: PipeTarget<Frame, Value>, Value>(_ target: Target, _ value: Value) {
        apply = { frame in target.sending(value, into: frame) }
        isCarry = target.isCarry
    }
}

/// Runs the synchronous pipe and dispatches asynchronous sinks after publication.
@MainActor
public final class PipeRuntime<Root: PipeRoot> {
    /// Observes a committed frame synchronously, before any effect it triggered runs.
    /// The final turn in an input's feedback chain sets `endsChain` to true.
    public var didCommit: (@MainActor (_ turn: PipeTurn<Root.Frame>, _ endsChain: Bool) -> Void)?
    public private(set) var lastTurn: PipeTurn<Root.Frame>
    public let outputs: Root.Outputs

    package var context: EffectContext
    package var hasRunnableEffects: Bool {
        runner.hasRunnableWork
    }

    package var observeTurn: ((PipeTurn<Root.Frame>, [Int: Animation]) -> Void)?
    package var scheduleFeedback: ((@escaping @MainActor @Sendable () -> Void) -> Void)?

    private var draining = false
    private var frame: Root.Frame
    private let graph: PipeGraph<Root.Frame>
    private var lastEnqueuedTime: ContinuousClock.Instant
    private var loops: Deque<PipeCommand<Root.Frame>> = []
    private var pending: Deque<(
        command: PipeCommand<Root.Frame>,
        now: ContinuousClock.Instant,
        ticket: EffectRunner.Ticket?
    )> = []
    private let runner: EffectRunner

    public init(
        _ root: Root,
        context: EffectContext = .current,
        executor: (any TaskExecutor)? = nil
    ) {
        self.context = context
        runner = EffectRunner(executor: executor)
        let graph = PipeGraph(root.body.stages(for: Root.Frame.self))
        self.graph = graph
        let initial = graph.initialize()
        let now = context.time().now
        lastEnqueuedTime = now
        let settled = graph.evaluate(before: initial, turn: PipeTurn(frame: initial, now: now, number: 0)).frame
        outputs = Root.Outputs(frame: settled)
        lastTurn = PipeTurn(frame: settled, now: now, number: 0)
        var captured = graph.capture(settled)
        captured.clearEvents()
        frame = captured
    }

    public func send<Target: PipeTarget<Root.Frame, Void>>(_ target: KeyPath<Root.Inputs, Target>) {
        send(target, ())
    }

    public func send<Target: PipeTarget<Root.Frame, Value>, Value>(
        _ target: KeyPath<Root.Inputs, Target>,
        _ value: Value
    ) {
        enqueue(PipeCommand(Root.Inputs()[keyPath: target], value))
    }

    public func value<Trigger: PipeTrigger<Root.Frame, Value>, Value>(
        _ signal: KeyPath<Root.Signals, Trigger>
    ) -> Value? {
        Root.Signals()[keyPath: signal].emitted(in: lastTurn.frame)
    }

    package nonisolated func cancelEffects() {
        runner.cancelAll()
    }

    private func enqueue(_ command: PipeCommand<Root.Frame>, ticket: EffectRunner.Ticket? = nil) {
        if let ticket, !runner.isCurrent(ticket) {
            return
        }
        if !command.isCarry {
            lastEnqueuedTime = max(lastEnqueuedTime, context.time().now)
        }
        pending.append((command, lastEnqueuedTime, ticket))
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while let (command, now, ticket) = pending.popFirst() {
            if let ticket, !runner.isCurrent(ticket) {
                continue
            }
            guard let next = command.apply(frame) else { continue }
            if command.isCarry {
                frame = next
                continue
            }
            var followUp = commit(next, now: now)
            var remaining = 63
            while let next = followUp {
                // As the graphs it replaced did, a long chain stops a debug build, never a release one.
                assert(remaining > 0, "Pipe Loop exceeded 64 turns.")
                remaining -= 1
                followUp = commit(next, now: now)
            }
        }
    }

    private func commit(_ next: Root.Frame, now: ContinuousClock.Instant) -> Root.Frame? {
        let before = frame
        let number = lastTurn.number + 1
        let settled = graph.evaluate(before: before, turn: PipeTurn(frame: next, now: now, number: number))
        let turn = PipeTurn(frame: settled.frame, now: now, number: number)
        lastTurn = turn
        frame = graph.capture(settled.frame)
        frame.clearEvents()

        var resetEvents: Set<Int> = []
        for (_, sink) in graph.effects {
            if let reset = sink.reset, reset.emitted(in: turn.frame) != nil,
               resetEvents.insert(reset._pipeID).inserted
            {
                runner.reset(event: reset._pipeID)
            }
        }

        outputs.publish(animations: settled.animations, frame: settled.frame)
        observeTurn?(turn, settled.animations)
        for stage in graph.loops where stage.edges.contains(where: { $0.wakes(before, turn.frame) }) {
            if let command = stage.loop?(turn) {
                loops.append(command)
            }
        }
        // An equality-gated Input may ignore the loop's value. Skip such
        // commands before telling observers whether this turn ends the chain.
        var followUp: Root.Frame?
        while followUp == nil, let command = loops.popFirst() {
            followUp = command.apply(frame)
        }
        didCommit?(turn, followUp == nil)
        for (slot, sink) in graph.effects {
            sink.dispatch(EffectDispatch(
                before: before,
                context: context,
                feedback: { [weak self] command, ticket in self?.receiveFeedback(command, ticket: ticket) },
                runner: runner,
                slot: slot,
                turn: turn
            ))
        }
        return followUp
    }

    private func receiveFeedback(_ command: PipeCommand<Root.Frame>, ticket: EffectRunner.Ticket) {
        guard let scheduleFeedback else {
            enqueue(command, ticket: ticket)
            return
        }
        guard runner.retainDelivery(ticket) else { return }
        scheduleFeedback { [weak self] in
            guard let self else { return }
            defer { runner.releaseDelivery(ticket) }
            enqueue(command, ticket: ticket)
        }
    }
}
