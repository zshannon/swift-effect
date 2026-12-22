import AsyncAlgorithms
import EffectSwift
import EffectSwiftTesting
import SwiftUI
import Synchronization
import Testing

private enum ImpactStyle: Equatable, Sendable {
    case soft
}

@Service
private protocol Haptics: Sendable {
    func impact(_ style: ImpactStyle) async
}

@Pipe
private struct Feedback {
    var body: some Pipeline {
        Event(\.answer, Int.self)
        Event(\.begin, Int.self)
        Event(\.followup)
        Scan(\.sum, Int.self, initial: 0, survives: "running sum") { sum, turn in
            sum + (turn.answer ?? 0) + (turn.followup ? 100 : 0)
        }
        Loop(\.followup) { turn in turn.answer == 2 }
        Output(\.total, Int.self, animation: { _ in .linear }) { turn in turn.sum }
        Effect(on: \.begin, sends: \.answer, strategy: .merge, survives: "complete each request") { value, _ in
            await use(Haptics.self).impact(.soft)
            return await Self.answers(start: value)
        }
    }

    @concurrent
    private static func answers(start: Int) async -> AsyncStream<Int> {
        AsyncStream { stream in
            for value in start ..< start + 3 {
                stream.yield(value)
            }
            stream.finish()
        }
    }
}

@Pipe
private struct ResetBeforeDelivery {
    var body: some Pipeline {
        Event(\.answer, Int.self)
        Event(\.begin)
        Event(\.fresh)
        Scan(\.sum, Int.self, initial: 0, survives: "running sum") { sum, turn in sum + (turn.answer ?? 0) }
        Loop(\.fresh) { turn in turn.answer == 1 }
        Output(\.total, Int.self) { turn in turn.sum }
        Effect(on: \.begin, reset: \.fresh, sends: \.answer, strategy: .merge) { _ -> AsyncStream<Int> in
            AsyncStream { stream in
                stream.yield(1)
                stream.yield(2)
                stream.finish()
            }
        }
    }
}

/// Marks debounce's upstream clock reads independently of turn and effect timestamps.
private final class DebounceClock: Clock {
    var latestRead: ContinuousClock.Instant? {
        reads.values.last
    }

    var minimumResolution: Duration {
        time.minimumResolution
    }

    var now: ContinuousClock.Instant {
        let instant = time.now
        reads.record(instant)
        return instant
    }

    let time = TestClock()

    private let reads = Recording<ContinuousClock.Instant>()

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        try await time.sleep(until: deadline, tolerance: tolerance)
    }
}

@Pipe
private struct Timed {
    var body: some Pipeline {
        Input(\.debounced, Int.self, initial: 0)
        Input(\.timer, Int.self, initial: 0)
        Carry(\.channel, AsyncChannel<Int>.self)
        Carry(\.clock, DebounceClock.self)
        Event(\.begin)
        Event(\.fresh)
        Event(\.park)
        Event(\.pulse, Int.self)
        Scan(\.pulseTime, ContinuousClock.Instant?.self, initial: nil, survives: "capture input time") { _, turn in
            turn.pulse != nil ? turn.now : nil
        }
        Output(\.latest, Int.self) { turn in turn.debounced }
        Output(\.ticks, Int.self) { turn in turn.timer }
        Effect(on: \.begin, sends: \.debounced, strategy: .merge, survives: "open stream") { turn in
            turn.channel!.debounce(for: .seconds(1), clock: turn.clock!)
        }
        Effect(on: \.pulse, strategy: .merge, survives: "feeds the open stream") { value, turn in
            await turn.channel?.send(value)
        }
        Effect(on: \.pulse, reset: \.fresh, sends: \.timer, strategy: .switch) { value, _ in
            do {
                try await use(Time.self).sleep(for: .seconds(2))
                return value
            } catch {
                return nil
            }
        }
        Effect(on: \.park, reset: \.fresh, strategy: .merge) { _ in
            try? await use(Time.self).sleep(for: .seconds(90))
        }
    }
}

@Pipe
private struct Parked {
    var body: some Pipeline {
        Event(\.begin)
        Effect(on: \.begin, strategy: .merge, survives: "park until the test ends") { _ in
            do {
                try await use(Time.self).sleep(for: .seconds(90))
            } catch {
                await Self.recordCancellation(finished)
            }
        }
    }

    let finished: AsyncStream<Bool>.Continuation

    @concurrent
    private static func recordCancellation(_ finished: AsyncStream<Bool>.Continuation) async {
        finished.yield(Task.isCancelled)
        finished.finish()
    }
}

@Pipe
private struct TurnStamps {
    var body: some Pipeline {
        Event(\.begin)
        Event(\.external)
        Event(\.followup)
        Scan(\.stamp, ContinuousClock.Instant?.self, initial: nil, survives: "observe stamp") { _, turn in
            turn.begin || turn.followup ? turn.now : nil
        }
        Loop(\.followup) { turn in turn.begin }
    }
}

@Pipe
private struct CancelledStream {
    var body: some Pipeline {
        Event(\.answer, Int.self)
        Event(\.begin)
        Effect(on: \.begin, sends: \.answer, strategy: .merge, survives: "probe") { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return AsyncStream<Int>(unfolding: {
                guard pulls.values.isEmpty else { return nil }
                pulls.record(1)
                return 1
            })
        }
    }

    let pulls: Recording<Int>
}

private enum FixtureInput: Decodable {
    case pulse(Int)
}

@MainActor
struct EffectSwiftTestingTests {
    @Test(arguments: 0 ..< 64)
    func parallelOffActorWorkAndFeedbackProduceTheSameTrace(_ run: Int) async {
        let haptics = Recording<HapticsLayer.Call>()
        let pipe = TestPipe(Feedback()) { HapticsLayer.recording(into: haptics) }
        await pipe.send(\.begin, 1)

        let expected: [PipeTurnRecord<Feedback>] = [
            .init(events: [.init(name: "begin")], values: .init(total: 0)),
            .init(animations: ["total": .linear], events: [.init(name: "answer")], values: .init(total: 1)),
            .init(animations: ["total": .linear], events: [.init(name: "answer")], values: .init(total: 3)),
            .init(animations: ["total": .linear], events: [.init(name: "followup")], values: .init(total: 103)),
            .init(animations: ["total": .linear], events: [.init(name: "answer")], values: .init(total: 106)),
        ]
        #expect(pipe.initialTurn == .init(values: .init(total: 0)))
        #expect(pipe.trace == expected, "Run \(run)")
        #expect(pipe.value(\.sum) == 106)
        #expect(pipe.lastAnimation(for: "total") == .linear)
        #expect(haptics.values == [.impact(.soft)])
    }

    @Test
    func aSendAndItsLoopUseOneInstant() async {
        let origin = ContinuousClock.now
        let reads = Mutex(0)
        let pipe = TestPipe(TurnStamps()) {
            TimeLayer(now: {
                reads.withLock { count in
                    defer { count += 1 }
                    return origin + .seconds(count)
                }
            })
        }
        let stamps = Recording<ContinuousClock.Instant>()
        pipe.observeTurn = { turn in stamps.record(turn.now) }
        await pipe.send(\.begin)
        await pipe.send(\.begin)
        #expect(stamps.values == [
            origin + .seconds(1), origin + .seconds(1), origin + .seconds(2), origin + .seconds(2),
        ])
        #expect(reads.withLock { $0 } == 3)
    }

    @Test
    func reentrantSendWaitsForTheOriginatingLoopChain() {
        let origin = ContinuousClock.now
        let time = Mutex(origin)
        let runtime = PipeRuntime(TurnStamps(), context: EffectContext().providing(TimeLayer(now: {
            time.withLock { $0 }
        })))
        var events: [String] = []
        var stamps: [ContinuousClock.Instant] = []
        runtime.observeTurn = { [weak runtime] turn, _ in
            guard let runtime else { return }
            stamps.append(turn.now)
            if TurnStamps.Signals().begin.emitted(in: turn.frame) != nil {
                events.append("begin")
                time.withLock { $0 = origin + .seconds(10) }
                runtime.send(\.external)
            } else if TurnStamps.Signals().followup.emitted(in: turn.frame) != nil {
                events.append("followup")
            } else {
                events.append("external")
            }
        }
        runtime.send(\.begin)
        time.withLock { $0 = origin }
        runtime.send(\.external)
        #expect(events == ["begin", "followup", "external", "external"])
        #expect(stamps == [origin, origin, origin + .seconds(10), origin + .seconds(10)])
    }

    @Test
    func anAlreadyCancelledStreamDoesNotPullOrDeliver() async {
        let pulls = Recording<Int>()
        let pipe = TestPipe(CancelledStream(pulls: pulls))
        await pipe.send(\.begin)
        #expect(pulls.values.isEmpty)
        #expect(pipe.trace.map(\.events) == [[.init(name: "begin")]])
    }

    @Test
    func aResetInvalidatesLaterFeedbackFromTheSameCompletedEffect() async {
        let pipe = TestPipe(ResetBeforeDelivery())
        await pipe.send(\.begin)

        #expect(pipe.trace.map(\.events) == [
            [.init(name: "begin")],
            [.init(name: "answer")],
            [.init(name: "fresh")],
        ])
        #expect(pipe.total == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func timedMarblesSettleOpenStreamsAndParkedSleepers() async throws {
        let clock = DebounceClock()
        let origin = clock.time.now
        let channel = AsyncChannel<Int>()
        defer { channel.finish() }
        let pipe = TestPipe(Timed()) { clock.time }
        typealias Step = Marble<Timed>

        await pipe.run(clock: clock.time) {
            Step.send(\.channel, channel)
            Step.send(\.clock, clock)
            Step.send(\.begin)
            Step.send(\.park)
            Step.send(\.pulse, 1)
        }
        // AsyncAlgorithms starts an unstructured task. Synchronize its first clock read
        // while virtual time is stationary before driving the next burst input.
        try await settle(pipe) { clock.time.sleeperCount == 3 }
        await pipe.run(clock: clock.time) {
            Step.wait(.milliseconds(500))
            Step.send(\.pulse, 2)
        }
        try await settle(pipe) { clock.latestRead == origin + .milliseconds(500) }
        await pipe.run(clock: clock.time) { .wait(.milliseconds(999)) }
        #expect(pipe.latest == 0)
        #expect(pipe.ticks == 0)
        #expect(pipe.value(\.pulseTime) == .some(origin + .milliseconds(500)))

        await pipe.run(clock: clock.time) { .wait(.milliseconds(1)) }
        try await settle(pipe) { pipe.latest == 2 }
        #expect(pipe.ticks == 0)
        await pipe.run(clock: clock.time) { .wait(.seconds(1)) }
        #expect(pipe.ticks == 2)
        #expect(clock.time.sleeperCount == 1)
        await pipe.send(\.fresh)
        #expect(clock.time.sleeperCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingAParkedPipeReleasesCancellationJobs() async {
        let clock = TestClock()
        let finished = AsyncStream.makeStream(of: Bool.self)
        var pipe: TestPipe<Parked>? = TestPipe(Parked(finished: finished.continuation)) { clock }
        await pipe?.send(\.begin)
        #expect(clock.sleeperCount == 1)
        pipe = nil
        #expect(clock.sleeperCount == 0)

        var cancellations = finished.stream.makeAsyncIterator()
        #expect(await cancellations.next() == true)
    }

    @Test
    func replaysJSONLUsingTheOriginalIntervals() async throws {
        let clock = TestClock()
        let origin = clock.now
        let fixture = try JSONLReplay.decode("""
        {"time": 982982.25, "input": {"pulse": {"_0": 5}}}
        {"time": 982983.75, "input": {"pulse": {"_0": 6}}}
        """, as: FixtureInput.self)
        let pipe = TestPipe(Timed()) { clock }
        await pipe.replay(fixture, clock: clock) { input, pipe in
            switch input {
            case let .pulse(value):
                await pipe.send(\.pulse, value)
            }
        }
        #expect(pipe.trace.map(\.events) == [[.init(name: "pulse")], [.init(name: "pulse")]])
        #expect(pipe.value(\.pulseTime) == .some(origin + .milliseconds(1500)))
        #expect(clock.sleeperCount == 1)
        await pipe.send(\.fresh)
        #expect(clock.sleeperCount == 0)
    }

    private func settle(_ pipe: TestPipe<Timed>, until condition: () -> Bool) async throws {
        while !condition() {
            try Task.checkCancellation()
            await pipe.settle()
        }
    }
}
