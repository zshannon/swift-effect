import EffectSwift
import Synchronization

/// A manually advanced clock for turns, effect sleeps, and clock-based async sequences.
@Layer(for: Time.self)
public final class TestClock: Clock, Time {
    public var minimumResolution: Duration {
        .nanoseconds(1)
    }

    public var now: ContinuousClock.Instant {
        state.withLock(\.now)
    }

    public var sleeperCount: Int {
        state.withLock(\.sleepers.count)
    }

    private struct Sleeper {
        let activity: EffectRunner.Activity?
        let deadline: ContinuousClock.Instant
        let id: UInt64
        let wait: UInt64?
        let wake: CheckedContinuation<Void, any Error>

        func resume(with result: Result<Void, any Error>) {
            if let wait {
                activity?.resume(wait)
            }
            wake.resume(with: result)
        }
    }

    private struct State {
        var nextID: UInt64 = 0
        var now: ContinuousClock.Instant
        var sleepers: [Sleeper] = []
    }

    private let state: Mutex<State>

    public init(now: ContinuousClock.Instant = .now) {
        state = Mutex(State(now: now))
    }

    /// Moves the clock forward and resumes due sleepers in deadline and registration order.
    public func advance(by duration: Duration) {
        precondition(duration >= .zero, "TestClock cannot advance backwards.")
        let due = state.withLock { state in
            state.now += duration
            let due = state.sleepers.filter { $0.deadline <= state.now }
            state.sleepers.removeAll { $0.deadline <= state.now }
            return due.sorted { ($0.deadline, $0.id) < ($1.deadline, $1.id) }
        }
        for sleeper in due {
            sleeper.resume(with: .success(()))
        }
    }

    public func sleep(for duration: Duration) async throws {
        try await sleep(until: now + duration, tolerance: nil)
    }

    public func sleep(until deadline: ContinuousClock.Instant, tolerance _: Duration?) async throws {
        let activity = EffectRunner.Activity.current
        let wait = activity?.park()
        let id = state.withLock { state in
            state.nextID += 1
            return state.nextID
        }
        defer {
            if let wait {
                activity?.resumed(wait)
            }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                let result: Result<Void, any Error>? = state.withLock { state in
                    if Task.isCancelled {
                        return .failure(CancellationError())
                    }
                    if deadline <= state.now {
                        return .success(())
                    }
                    state.sleepers.append(Sleeper(
                        activity: activity,
                        deadline: deadline,
                        id: id,
                        wait: wait,
                        wake: wake
                    ))
                    return nil
                }
                if let result {
                    wake.resume(with: result)
                }
            }
        } onCancel: {
            let sleeper = state.withLock { state in
                state.sleepers.firstIndex { $0.id == id }.map { state.sleepers.remove(at: $0) }
            }
            sleeper?.resume(with: .failure(CancellationError()))
        }
        try Task.checkCancellation()
    }
}
