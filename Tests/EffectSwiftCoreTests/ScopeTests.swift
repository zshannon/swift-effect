@_spi(Testing) import EffectSwiftCore
import Synchronization
import Testing

private enum ScopeFailure: Error, Equatable {
    case cleanup(Int)
    case operation
}

private enum ScopeLocal {
    @TaskLocal static var value = 0
}

struct EffectSwiftCoreTests {
    @Test(arguments: [ScopeShield.automatic, .task])
    func cleanupIsShieldedAndPreservesTaskLocals(shield: ScopeShield) async {
        let released = Mutex<[Int]>([])
        let job = Task {
            try await ScopeLocal.$value.withValue(17) {
                try await withScope(shield: shield) { scope in
                    for value in 1 ... 3 {
                        _ = try await scope.acquire {
                            value
                        } release: { value in
                            try Task.checkCancellation()
                            #expect(ScopeLocal.value == 17)
                            released.withLock { $0.append(value) }
                            throw ScopeFailure.cleanup(value)
                        }
                    }
                    throw ScopeFailure.operation
                }
            }
        }
        job.cancel()
        await #expect(throws: ScopeFailure.operation) { try await job.value }
        #expect(released.withLock { $0 } == [3, 2, 1])
    }

    @Test(arguments: [ScopeShield.automatic, .task])
    func cleanupErrorsFollowLIFOOrder(shield: ScopeShield) async {
        do {
            try await withScope(shield: shield) { scope in
                for value in 1 ... 2 {
                    _ = try await scope.acquire {
                        value
                    } release: {
                        throw ScopeFailure.cleanup($0)
                    }
                }
            }
            Issue.record("Expected ordered cleanup errors.")
        } catch let failure as ScopeCleanupError {
            #expect(failure.errors.compactMap { $0 as? ScopeFailure } == [.cleanup(2), .cleanup(1)])
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func anAcquireDuringDrainReleasesImmediately() async throws {
        let began = AsyncStream.makeStream(of: Void.self)
        let end = AsyncStream.makeStream(of: Void.self)
        let escaped = AsyncStream.makeStream(of: Scope.self)
        let released = Mutex(false)
        let job = Task {
            try await withScope { scope in
                escaped.continuation.yield(scope)
                _ = try await scope.acquire {
                    0
                } release: { _ in
                    began.continuation.yield()
                    var iterator = end.stream.makeAsyncIterator()
                    await iterator.next()
                }
            }
        }
        var beginning = began.stream.makeAsyncIterator()
        var scopes = escaped.stream.makeAsyncIterator()
        _ = await beginning.next()
        let scope = try #require(await scopes.next())
        await #expect(throws: ScopeClosedError.self) {
            try await scope.acquire {
                42
            } release: { value in
                #expect(value == 42)
                released.withLock { $0 = true }
            }
        }
        #expect(released.withLock { $0 })
        end.continuation.yield()
        try await job.value
    }
}
