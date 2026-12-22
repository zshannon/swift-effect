import EffectSwiftCore
import Synchronization
import Testing

@MainActor
extension EffectSwiftCoreTests {
    @Test
    func resetCancelsOnlyItsDomainAndInvalidatesQueuedTickets() async throws {
        let runner = EffectRunner()
        let active = AsyncStream.makeStream(of: EffectRunner.Ticket.self)
        let parked = AsyncStream.makeStream(of: Void.self)
        let cancelled = Mutex(false)
        let survived = AsyncStream.makeStream(of: Bool.self)
        let survivorGate = AsyncStream.makeStream(of: Void.self)

        runner.start(domain: .event(0)) { [weak runner] ticket in
            await withTaskCancellationHandler {
                active.continuation.yield(ticket)
                var iterator = parked.stream.makeAsyncIterator()
                _ = await iterator.next()
            } onCancel: {
                #expect(runner?.isCurrent(ticket) == false)
                cancelled.withLock { $0 = true }
            }
        }
        var tickets = active.stream.makeAsyncIterator()
        let reset = try #require(await tickets.next())

        runner.start(domain: .never) { [weak runner] ticket in
            active.continuation.yield(ticket)
            var iterator = survivorGate.stream.makeAsyncIterator()
            _ = await iterator.next()
            survived.continuation.yield(runner?.isCurrent(ticket) == true && !Task.isCancelled)
        }
        let survivor = try #require(await tickets.next())
        let queued = Task { @MainActor in runner.isCurrent(reset) }
        runner.reset(event: 0)

        #expect(cancelled.withLock { $0 })
        #expect(runner.isCurrent(survivor))
        #expect(await queued.value == false)
        survivorGate.continuation.yield()
        var answers = survived.stream.makeAsyncIterator()
        #expect(await answers.next() == true)
        parked.continuation.finish()
    }

    @Test
    func replacingOneKeyKeepsTheOtherKey() async throws {
        struct Key: SendableHashable { let value: Int }
        let runner = EffectRunner()
        let started = AsyncStream.makeStream(of: EffectRunner.Ticket.self)
        let parked = (0 ..< 3).map { _ in AsyncStream.makeStream(of: Void.self) }
        func work(_ stream: AsyncStream<Void>) -> @MainActor @Sendable (EffectRunner.Ticket) async -> Void {
            { ticket in
                started.continuation.yield(ticket)
                var gate = stream.makeAsyncIterator()
                _ = await gate.next()
            }
        }
        var tickets = started.stream.makeAsyncIterator()
        runner.start(domain: .never, key: Key(value: 0), replacing: 0, work(parked[0].stream))
        let first = try #require(await tickets.next())
        runner.start(domain: .never, key: Key(value: 1), replacing: 0, work(parked[1].stream))
        let other = try #require(await tickets.next())
        runner.start(domain: .never, key: Key(value: 0), replacing: 0, work(parked[2].stream))
        let replacement = try #require(await tickets.next())
        #expect(!runner.isCurrent(first))
        #expect(runner.isCurrent(other))
        #expect(runner.isCurrent(replacement))
        for gate in parked {
            gate.continuation.finish()
        }
    }

    @Test
    func deinitCancelsSynchronously() async {
        var runner: EffectRunner? = EffectRunner()
        let started = AsyncStream.makeStream(of: Void.self)
        let parked = AsyncStream.makeStream(of: Void.self)
        let cancelled = Mutex(false)
        runner?.start(domain: .never) { _ in
            await withTaskCancellationHandler {
                started.continuation.yield()
                var iterator = parked.stream.makeAsyncIterator()
                _ = await iterator.next()
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        runner = nil
        #expect(cancelled.withLock { $0 })
    }
}
