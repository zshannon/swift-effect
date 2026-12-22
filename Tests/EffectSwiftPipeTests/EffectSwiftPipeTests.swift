import AsyncAlgorithms
import EffectSwift
import SwiftUI
import Synchronization
import Testing

@Pipe
private struct Diamond {
    var body: some Pipeline {
        Output(\.total, Int.self) { turn in turn.double + turn.triple }
        Output(\.first, Int.self, animation: { turn in turn.animate ? .linear : nil }) { turn in turn.double }
        Output(\.second, Int.self, animation: { turn in turn.animate ? .spring : nil }) { turn in turn.triple }
        Output(\.quiet, Int.self) { turn in turn.quietValue }
        Map(\.double, Int.self) { turn in turn.number * 2 }
        Map(\.triple, Int.self) { turn in turn.number * 3 }
        Map(\.quietValue, Int.self) { turn in turn.number + turn.sample.offset }
        Input(\.number, Int.self, initial: 1)
        Input(\.offset, Int.self, initial: 0)
        Input(\.animate, Bool.self, initial: true)
    }
}

@Pipe
private struct Temporal {
    var body: some Pipeline {
        Input(\.level, Int.self, initial: 2)
        Input(\.independent, Int.self, initial: 0)
        Event(\.fresh)
        Event(\.report, Int.self)
        Delay(\.held, Int.self, initial: -10, of: \.derived)
        Map(\.derived, Int.self) { turn in turn.level * 2 }
        Pairwise(\.levelPair, of: \.level, reset: \.fresh)
        Pairwise(\.reportPair, of: \.report, reset: \.fresh)
        Pairwise(\.seeded, initial: 9, of: \.report)
        Scan(\.levelTotal, Int.self, initial: 0, survives: "test") { sum, turn in
            sum + (turn.levelPair?.previous ?? 0)
        }
        Scan(\.seen, Int.self, initial: -20, survives: "test") { _, turn in
            turn.independent + turn.held
        }
        Output(\.mountSeed, Int.self) { turn in turn.held }
        Output(\.observed, Int.self) { turn in turn.seen }
    }
}

@Pipe
private struct Pulses {
    var body: some Pipeline {
        Event(\.fresh)
        Event(\.report, Int.self)
        Event(\.pulse, Int.self)
        Event(\.next)
        Scan(\.fold, Int.self, emits: \.pulse, initial: 0, reset: \.fresh) { state, turn in
            (state, turn.report)
        }
        Scan(\.count, Int.self, initial: 0, onReset: { $0 * 10 }, reset: \.fresh) { count, turn in
            count + (turn.pulse ?? 0)
        }
        Scan(\.freshCount, Int.self, initial: 0, reset: \.fresh) { count, turn in
            count + (turn.fresh ? 100 : (turn.report ?? 0))
        }
        Scan(\.loopCount, Int.self, initial: 0, survives: "test") { count, turn in
            count + (turn.next ? 1 : 0)
        }
        Output(\.total, Int.self) { turn in turn.count }
        Loop(\.next) { turn in turn.report != nil }
    }
}

@Pipe
private struct Streams {
    var body: some Pipeline {
        Carry(\.channel, AsyncChannel<Int>.self)
        Event(\.begin)
        Event(\.pulse, Int.self)
        Input(\.answer, Int.self, initial: 0)
        Output(\.result, Int.self) { turn in turn.answer }

        Effect(on: \.begin, sends: \.answer, strategy: .merge, survives: "subscription") { turn in
            turn.channel!.debounce(for: .milliseconds(100), clock: ContinuousClock())
        }
    }
}

private final class CountingTime: Time, EffectLayer {
    typealias Service = any Time

    let base = ContinuousClock.Instant.now
    let calls = Mutex(0)

    var asService: any Time {
        self
    }

    var now: ContinuousClock.Instant {
        calls.withLock { count in
            count += 1
            return base.advanced(by: .seconds(count))
        }
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

@Pipe
private struct Clocked {
    var body: some Pipeline {
        Event(\.tick)
        Scan(\.instant, ContinuousClock.Instant?.self, initial: nil, survives: "monotonic") { _, turn in
            turn.tick ? turn.now : nil
        }
    }
}

@Pipe
private struct SwitchBranches {
    var body: some Pipeline {
        Input(\.raw, Int.self, initial: 1)
        switch mode {
        case 0:
            Map(\.zero, Int.self) { $0.raw * 2 }
            Output(\.even, Int.self) { $0.zero }
        default:
            Output(\.other, Int.self) { turn in
                #if DEBUG
                    turn.raw + 1
                #else
                    turn.raw + 1
                #endif
            }
        }
    }

    let mode: Int
}

@Pipe
private struct UncomparablePath {
    struct Item: Sendable {
        let name: String
    }

    struct Box: Equatable, Sendable {
        let items: [Item]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.items.map(\.name) == rhs.items.map(\.name)
        }
    }

    var body: some Pipeline {
        Input(\.box, Box.self, initial: Box(items: [Item(name: "a")]))
        Input(\.`default`, Bool.self, initial: true)
        Map(\.first, String?.self) { turn in turn.default ? turn.box.items.first?.name : nil }
        Output(\.name, String?.self) { $0.first }
    }
}

@MainActor
struct EffectSwiftPipeTests {
    @Test(arguments: [0, 1])
    func switchMountsOnlyItsSelectedOutputs(_ mode: Int) {
        let runtime = PipeRuntime(SwitchBranches(mode: mode))
        #expect(runtime.outputs.even == (mode == 0 ? 2 : nil))
        #expect(runtime.outputs.other == (mode == 1 ? 2 : nil))
        runtime.send(\.raw, 3)
        #expect(runtime.outputs.even == (mode == 0 ? 6 : nil))
        #expect(runtime.outputs.other == (mode == 1 ? 4 : nil))
    }

    @Test
    func uncomparableProjectionWakesOnEverySourceChange() {
        let runtime = PipeRuntime(UncomparablePath())
        #expect(runtime.outputs.name == "a")
        for name in ["b", "c"] {
            runtime.send(\.box, .init(items: [.init(name: name)]))
            #expect(runtime.outputs.name == name)
        }
        runtime.send(\.`default`, false)
        #expect(runtime.outputs.name == nil)
    }

    @Test
    func diamondIsGlitchFreeAndOutputsNotifyAfterAtomicSwap() {
        let pipe = PipeRuntime(Diamond())
        let changes = Mutex<[String]>([])
        withObservationTracking { _ = pipe.outputs.first } onChange: {
            MainActor.assumeIsolated {
                changes.withLock { $0.append("first=\(pipe.outputs.first), second=\(pipe.outputs.second)") }
            }
        }
        withObservationTracking { _ = pipe.outputs.second } onChange: {
            MainActor.assumeIsolated {
                changes.withLock { $0.append("second=\(pipe.outputs.second), total=\(pipe.outputs.total)") }
            }
        }
        withObservationTracking { _ = pipe.outputs.total } onChange: {
            MainActor.assumeIsolated {
                changes.withLock { $0.append("total=\(pipe.outputs.total), first=\(pipe.outputs.first)") }
            }
        }
        pipe.send(\.number, 2)
        #expect(changes.withLock { $0 } == ["total=10, first=4", "first=4, second=6", "second=6, total=10"])
        #expect(pipe.outputs.total == 10)
        pipe.send(\.number, 2)
        #expect(pipe.lastTurn.number == 1)
    }

    @Test
    func samplingOrdersDependenciesWithoutWaking() {
        let pipe = PipeRuntime(Diamond())
        #expect(pipe.outputs.quiet == 1)
        pipe.send(\.offset, 11)
        #expect(pipe.outputs.quiet == 1)
        pipe.send(\.number, 2)
        #expect(pipe.outputs.quiet == 13)
    }

    @Test
    func delayCapturesSettledTurnZeroAndPairwiseIgnoresUnrelatedTurns() {
        let pipe = PipeRuntime(Temporal())
        #expect(pipe.outputs.mountSeed == -10)
        pipe.send(\.independent, 1)
        #expect(pipe.outputs.observed == 5)
        #expect(pipe.value(\.levelPair) == nil)
        pipe.send(\.level, 3)
        #expect(pipe.value(\.levelPair) == PipePair(current: 3, previous: 2))
        #expect(pipe.outputs.observed == 5)
        pipe.send(\.independent, 2)
        #expect(pipe.outputs.observed == 8)
        pipe.send(\.fresh)
        pipe.send(\.level, 5)
        #expect(pipe.value(\.levelPair) == PipePair(current: 5, previous: 3))
    }

    @Test
    func pairwiseEventSeedsAndResetsIndependentlyOfLevels() {
        let pipe = PipeRuntime(Temporal())
        pipe.send(\.report, 3)
        #expect(pipe.value(\.reportPair) == nil)
        #expect(pipe.value(\.seeded) == PipePair(current: 3, previous: 9))
        pipe.send(\.report, 3)
        #expect(pipe.value(\.reportPair) == PipePair(current: 3, previous: 3))
        pipe.send(\.fresh)
        pipe.send(\.report, 5)
        #expect(pipe.value(\.reportPair) == nil)
        #expect(pipe.value(\.seeded) == PipePair(current: 5, previous: 3))
    }

    @Test
    func unchangedScanStillEmitsAndResetBypassesItsFold() {
        let pipe = PipeRuntime(Pulses())
        pipe.send(\.report, 2)
        pipe.send(\.report, 2)
        #expect(pipe.outputs.total == 4)
        #expect(pipe.value(\.loopCount) == 2)
        #expect(pipe.lastTurn.number == 4)
        pipe.send(\.fresh)
        #expect(pipe.outputs.total == 40)
        #expect(pipe.value(\.freshCount) == 0)
    }

    @Test
    func clockIsReadExactlyOncePerCommittedTurn() {
        let time = CountingTime()
        let pipe = PipeRuntime(Clocked(), context: EffectContext().providing(time))
        #expect(pipe.lastTurn.now == time.base.advanced(by: .seconds(1)))
        pipe.send(\.tick)
        #expect(pipe.value(\.instant) == .some(time.base.advanced(by: .seconds(2))))
        #expect(time.calls.withLock { $0 } == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func asyncChannelDebounceSendsFeedbackAcrossTurns() async {
        let pipe = PipeRuntime(Streams())
        let channel = AsyncChannel<Int>()
        pipe.send(\.channel, channel)
        #expect(pipe.lastTurn.number == 0)
        pipe.send(\.begin)
        let updates = AsyncStream.makeStream(of: Int.self)
        withObservationTracking { _ = pipe.outputs.result } onChange: {
            MainActor.assumeIsolated { _ = updates.continuation.yield(pipe.outputs.result) }
        }
        defer { channel.finish() }
        pipe.send(\.pulse, 3)
        await channel.send(3)
        var iterator = updates.stream.makeAsyncIterator()
        #expect(await iterator.next() == 3)
        #expect(pipe.lastTurn.number == 3)
    }
}

private struct Accumulated: Equatable, Sendable {
    let id: Int
}

@Pipe
private struct DelayedFeedback {
    var body: some Pipeline {
        Input(\.delta, Int.self, initial: 1)
        Delay(\.held, Int.self, initial: 0, of: \.sum.id)
        Map(\.sum, Accumulated.self) { turn in Accumulated(id: turn.held + turn.delta) }
        Output(\.total, Int.self) { turn in turn.sum.id }
    }
}

extension EffectSwiftPipeTests {
    @Test
    func delayCutsACycleAndCapturesAProjectedField() {
        let pipe = PipeRuntime(DelayedFeedback())
        #expect(pipe.outputs.total == 1)
        pipe.send(\.delta, 2)
        #expect(pipe.outputs.total == 3)
        pipe.send(\.delta, 3)
        #expect(pipe.outputs.total == 6)
    }
}

@Pipe
private struct Deliveries {
    var body: some Pipeline {
        Carry(\.deliveries, AsyncStream<String>.Continuation.self)
        Event(\.batch, [String].self)
        Event(\.fresh)
        Effect(on: \.batch, reset: \.fresh, strategy: .serial) { batch, turn in
            for item in batch {
                // Each delivery suspends, as an awaited haptic call does.
                await Task.yield()
                guard !Task.isCancelled else { return }
                turn.deliveries?.yield(item)
            }
        }
    }
}

extension EffectSwiftPipeTests {
    @Test(.timeLimit(.minutes(1)))
    func serialEffectsDeliverBackToBackTriggersInOrder() async {
        let deliveries = AsyncStream.makeStream(of: String.self)
        let pipe = PipeRuntime(Deliveries())
        pipe.send(\.deliveries, deliveries.continuation)
        pipe.send(\.batch, ["haptic", "client(1)"])
        pipe.send(\.batch, ["client(2)"])
        var items = deliveries.stream.makeAsyncIterator()
        #expect(await items.next() == "haptic")
        #expect(await items.next() == "client(1)")
        #expect(await items.next() == "client(2)")
    }

    @Test(.timeLimit(.minutes(1)))
    func resetDropsQueuedSerialWorkAndTheSinkKeepsRunning() async {
        let deliveries = AsyncStream.makeStream(of: String.self)
        let pipe = PipeRuntime(Deliveries())
        pipe.send(\.deliveries, deliveries.continuation)
        pipe.send(\.batch, ["cancelled"])
        pipe.send(\.batch, ["dropped"])
        pipe.send(\.fresh)
        pipe.send(\.batch, ["after reset"])
        var items = deliveries.stream.makeAsyncIterator()
        #expect(await items.next() == "after reset")
    }
}

@Pipe
private struct GenericSelection<Item: Identifiable & Sendable> where Item.ID: Sendable {
    var body: some Pipeline {
        Carry(\.owner, String.self)
        Event(\.select, Item.self)
        Event(\.changed, Item.ID.self)
        Scan(\.selection, Item.ID?.self, emits: \.changed, initial: nil,
             survives: "the current selection")
        { current, turn in
            guard let item = turn.select, item.id != current else { return (current, nil) }
            return (item.id, item.id)
        }
        Output(\.selectedID, Item.ID?.self) { $0.selection }
    }
}

private struct SelectionItem: Identifiable, Sendable {
    let id: Int
}

@MainActor
@Test
func aGenericPipeKeepsItsSpecializedSlotsAndSnapshots() {
    let runtime = mountPipe(GenericSelection<SelectionItem>())
    let owner = "deck"
    runtime.send(\.owner, owner)
    runtime.send(\.select, SelectionItem(id: 42))

    #expect(runtime.outputs.selectedID == 42)
    #expect(runtime.value(\.changed) == 42)
    let turn = runtime.lastTurn
    #expect(GenericSelection<SelectionItem>.Snapshot(turn: turn).sample.selection == 42)
    #expect(GenericSelection<SelectionItem>.EffectSnapshot(turn: turn).owner == owner)

    runtime.send(\.select, SelectionItem(id: 42))
    #expect(runtime.value(\.changed) == nil)

    func assertDefault<Root: DefaultPipe>(_: Root.Type) {}
    assertDefault(GenericSelection<SelectionItem>.self)
}

@Pipe
private struct RepeatedLoop {
    var body: some Pipeline {
        Event(\.requested, Int.self)
        Input(\.value, Int.self, initial: 0)
        Loop(\.value) { $0.requested }
    }
}

@MainActor
@Test
func commitObserverEndsTheChainEvenWhenALoopRepeatsAnInput() {
    let runtime = mountPipe(RepeatedLoop())
    var endings: [Bool] = []
    runtime.didCommit = { _, endsChain in endings.append(endsChain) }

    runtime.send(\.requested, 1)
    runtime.send(\.requested, 1)

    #expect(endings == [false, true, true])
}
