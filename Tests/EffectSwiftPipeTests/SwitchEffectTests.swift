import EffectSwift
import Testing

@Pipe
private struct SwitchLatest {
    var body: some Pipeline {
        Event(\.query, Int.self)
        Event(\.fresh)
        Input(\.latest, Int.self, initial: 0)
        Output(\.result, Int.self) { turn in turn.latest }
        Effect(on: \.query, reset: \.fresh, sends: \.latest, strategy: .switch) { value, _ in
            do {
                try await use(Time.self).sleep(for: .seconds(value))
                return value
            } catch {
                return nil
            }
        }
    }
}

private final class ControlledTime: Time, EffectLayer {
    typealias Service = any Time

    var asService: any Time {
        self
    }

    let cancelled = AsyncStream.makeStream(of: Int.self)
    var now: ContinuousClock.Instant {
        .now
    }

    let started = AsyncStream.makeStream(of: Int.self)

    private let gates = (0 ... 3).map { _ in AsyncStream.makeStream(of: Void.self) }

    func resume(_ value: Int) {
        gates[value].continuation.yield()
    }

    func sleep(for duration: Duration) async throws {
        let value = Int(duration.components.seconds)
        try await withTaskCancellationHandler {
            started.continuation.yield(value)
            var iterator = gates[value].stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        } onCancel: {
            cancelled.continuation.yield(value)
        }
    }
}

extension EffectSwiftPipeTests {
    @Test
    func switchAndResetCancelSleepBeforeDeliveringFeedback() async {
        let time = ControlledTime()
        let pipe = PipeRuntime(SwitchLatest(), context: EffectContext().providing(time))
        var starts = time.started.stream.makeAsyncIterator()
        var cancels = time.cancelled.stream.makeAsyncIterator()

        pipe.send(\.query, 1)
        #expect(await starts.next() == 1)
        pipe.send(\.query, 2)
        #expect(await cancels.next() == 1)
        #expect(await starts.next() == 2)
        pipe.send(\.fresh)
        #expect(await cancels.next() == 2)
        #expect(pipe.outputs.result == 0)
        pipe.send(\.query, 3)
        #expect(await starts.next() == 3)

        let values = AsyncStream.makeStream(of: Int.self)
        withObservationTracking { _ = pipe.outputs.result } onChange: {
            MainActor.assumeIsolated { _ = values.continuation.yield(pipe.outputs.result) }
        }
        time.resume(3)
        var results = values.stream.makeAsyncIterator()
        #expect(await results.next() == 3)
        #expect(pipe.lastTurn.number == 5)
    }
}
