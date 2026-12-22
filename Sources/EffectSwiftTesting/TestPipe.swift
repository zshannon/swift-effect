import Dispatch
import EffectSwift
import SwiftUI

/// Mounts a live pipe with an executor and feedback queue owned by the test.
@MainActor
@dynamicMemberLookup
public final class TestPipe<Pipe: PipeRoot> {
    public let initialTurn: PipeTurnRecord<Pipe>
    /// Inspects typed event payloads in the frozen frame of each committed turn.
    public var observeTurn: (@MainActor (PipeTurn<Pipe.Frame>) -> Void)?
    public private(set) var trace: [PipeTurnRecord<Pipe>] = []

    private let executor = StepExecutor()
    private var feedback: [@MainActor @Sendable () -> Void] = []
    private let runtime: PipeRuntime<Pipe>

    public init(_ pipe: Pipe, @LayerBuilder providing layers: () -> EffectContext = { EffectContext() }) {
        runtime = PipeRuntime(pipe, context: layers(), executor: executor)
        initialTurn = PipeTurnRecord(values: runtime.outputs.snapshot())
        let wiring = Pipe.wiring
        runtime.observeTurn = { [weak self] turn, animations in
            guard let self else { return }
            let namedAnimations = animations.compactMap { id, animation in
                wiring.outputNames[id].map { ($0, animation) }
            }
            let events = wiring.events.compactMap { event in
                event.emitted(turn.frame) ? PipeEventRecord(name: event.name) : nil
            }
            trace.append(PipeTurnRecord(
                animations: Dictionary(uniqueKeysWithValues: namedAnimations),
                events: events,
                values: runtime.outputs.snapshot()
            ))
            observeTurn?(turn)
        }
        runtime.scheduleFeedback = { [weak self] delivery in
            self?.feedback.append(delivery)
        }
    }

    deinit {
        runtime.cancelEffects()
        executor.close()
    }

    public subscript<Value>(dynamicMember output: KeyPath<Pipe.Outputs, Value>) -> Value {
        runtime.outputs[keyPath: output]
    }

    /// The animation published for this output in the most recent turn, if any.
    public func lastAnimation(for output: String) -> Animation? {
        trace.last?.animations[output]
    }

    public func send(_ event: KeyPath<Pipe.Inputs, EventSlot<Pipe.Frame, Void>>) async {
        runtime.send(event)
        await settle()
    }

    public func send<Target: PipeTarget<Pipe.Frame, Value>, Value>(
        _ target: KeyPath<Pipe.Inputs, Target>,
        _ value: Value
    ) async {
        runtime.send(target, value)
        await settle()
    }

    /// Sends each value in order within one main-actor job, then settles once. Each value
    /// commits its own turn before any effect it triggered starts.
    public func send<Target: PipeTarget<Pipe.Frame, Value>, Value>(
        _ target: KeyPath<Pipe.Inputs, Target>,
        each values: [Value]
    ) async {
        for value in values {
            runtime.send(target, value)
        }
        await settle()
    }

    /// Drains the preferred executor and feedback mailbox, waiting for effect starts and
    /// clock continuations released by a test-controlled TestClock. Open streams and
    /// unadvanced sleepers may remain parked. Ready stream values are drained when the
    /// producer and iterator run through these executors.
    ///
    /// A foreign actor, detached task, or externally fed sequence can make work runnable
    /// after this returns. Synchronize explicitly with those producers before settling.
    public func settle() async {
        var quietCheckpoints = 0
        while quietCheckpoints < 2 {
            let jobs = executor.drain()
            let deliveries = feedback
            feedback.removeAll()
            for deliver in deliveries {
                deliver()
            }
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            let idle = jobs == 0 && deliveries.isEmpty && feedback.isEmpty
                && !executor.hasRunnableJobs && !runtime.hasRunnableEffects
            quietCheckpoints = idle ? quietCheckpoints + 1 : 0
        }
    }

    public func value<Trigger: PipeTrigger<Pipe.Frame, Value>, Value>(
        _ signal: KeyPath<Pipe.Signals, Trigger>
    ) -> Value? {
        runtime.value(signal)
    }
}
