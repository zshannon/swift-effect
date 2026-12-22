import EffectSwift

/// A typed step in a timed pipe test.
@MainActor
public struct Marble<Pipe: PipeRoot> {
    fileprivate let run: @MainActor (TestClock, TestPipe<Pipe>) async -> Void

    public static func send(_ event: KeyPath<Pipe.Inputs, EventSlot<Pipe.Frame, Void>>) -> Self {
        Self { _, pipe in await pipe.send(event) }
    }

    public static func send<Target: PipeTarget<Pipe.Frame, Value>, Value>(
        _ target: KeyPath<Pipe.Inputs, Target>,
        _ value: Value
    ) -> Self {
        Self { _, pipe in await pipe.send(target, value) }
    }

    public static func wait(_ duration: Duration) -> Self {
        Self { clock, pipe in
            clock.advance(by: duration)
            await pipe.settle()
        }
    }
}

@resultBuilder
public enum MarbleBuilder<Pipe: PipeRoot> {
    public static func buildBlock(_ steps: Marble<Pipe>...) -> [Marble<Pipe>] {
        steps
    }

    public static func buildExpression(_ step: Marble<Pipe>) -> Marble<Pipe> {
        step
    }
}

public extension TestPipe {
    /// Runs the script against the same clock supplied as the pipe's Time layer.
    func run(clock: TestClock, @MarbleBuilder<Pipe> _ script: () -> [Marble<Pipe>]) async {
        for step in script() {
            await step.run(clock, self)
        }
    }
}
