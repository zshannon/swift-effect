import Synchronization

public enum ResetDomain: Hashable, Sendable {
    case event(Int)
    case never
}

/// Owns scheduled effects and invalidates feedback when its effect is replaced or reset.
public final class EffectRunner: Sendable {
    public struct Ticket: Sendable {
        fileprivate let domain: ResetDomain
        fileprivate let domainEpoch: UInt64
        fileprivate let generation: UInt64
        fileprivate let slot: Slot
    }

    fileprivate enum Slot: Hashable, Sendable {
        case merged(UInt64)
        case switched(Int, (any SendableHashable)?)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.merged(lhs), .merged(rhs)):
                lhs == rhs
            case let (.switched(leftSink, leftKey), .switched(rightSink, rightKey)):
                leftSink == rightSink && leftKey?.erased == rightKey?.erased
            default:
                false
            }
        }

        func hash(into hasher: inout Hasher) {
            switch self {
            case let .merged(id):
                hasher.combine(0)
                hasher.combine(id)
            case let .switched(sink, key):
                hasher.combine(1)
                hasher.combine(sink)
                hasher.combine(key?.erased)
            }
        }
    }

    /// The preferred executor sees queued off-actor jobs. A controlled suspension
    /// also announces its wake before it makes an actor-isolated continuation runnable.
    package final class Activity: Sendable {
        @TaskLocal package static var current: Activity?
        fileprivate var hasResumption: Bool {
            resumptions.withLock { !$0.isEmpty }
        }

        private let resumptions = Mutex<Set<UInt64>>([])
        private let sequence = Mutex<UInt64>(0)

        package func park() -> UInt64 {
            sequence.withLock { next in
                next &+= 1
                return next
            }
        }

        package func resume(_ wait: UInt64) {
            resumptions.withLock { _ = $0.insert(wait) }
        }

        package func resumed(_ wait: UInt64) {
            resumptions.withLock { _ = $0.remove(wait) }
        }
    }

    private struct Entry {
        let activity: Activity?
        var pendingDeliveries = 0
        var started = false
        var task: Task<Void, Never>?
        let ticket: Ticket
    }

    /// Serial work waiting for its sink's running effect. It joins the running table only
    /// when it starts, so a quiet checkpoint never waits on work that cannot run yet.
    private struct Queued {
        let ticket: Ticket
        let work: @MainActor @Sendable (Ticket) async -> Void
    }

    private struct State {
        var generation: UInt64 = 0
        var resetEpochs: [ResetDomain: UInt64] = [:]
        var running: [Slot: Entry] = [:]
        var serial: [Int: [Queued]] = [:]
    }

    package var hasRunnableWork: Bool {
        state.withLock { $0.running.values.contains { !$0.started || $0.activity?.hasResumption == true } }
    }

    private let executor: (any TaskExecutor)?
    private let state = Mutex(State())

    public init(executor: (any TaskExecutor)? = nil) {
        self.executor = executor
    }

    deinit {
        cancelAll()
    }

    package func cancelAll() {
        let tasks = state.withLock { state in
            let tasks = state.running.values.compactMap(\.task)
            state.running.removeAll()
            state.serial.removeAll()
            return tasks
        }
        for task in tasks {
            task.cancel()
        }
    }

    public func reset(event: Int) {
        let domain = ResetDomain.event(event)
        let tasks = state.withLock { state in
            state.resetEpochs[domain, default: 0] &+= 1
            for (sink, queue) in state.serial {
                state.serial[sink] = queue.filter { $0.ticket.domain != domain }
            }
            return state.running.compactMap { slot, entry in
                entry.ticket.domain == domain ? state.running.removeValue(forKey: slot)?.task : nil
            }
        }
        for task in tasks {
            task.cancel()
        }
    }

    public func isCurrent(_ ticket: Ticket) -> Bool {
        state.withLock { state in
            state.resetEpochs[ticket.domain, default: 0] == ticket.domainEpoch
                && state.running[ticket.slot]?.ticket.generation == ticket.generation
        }
    }

    /// Submission and delivery share the main actor so there is no suspension between validation and application.
    /// Work for a `serializing` sink starts only after the sink's previous work finishes, in submission order.
    @MainActor
    public func start(
        domain: ResetDomain,
        key: (any SendableHashable)? = nil,
        replacing sink: Int? = nil,
        serializing serialSink: Int? = nil,
        _ work: @escaping @MainActor @Sendable (Ticket) async -> Void
    ) {
        let (ticket, waits) = state.withLock { state in
            state.generation &+= 1
            let ticket = Ticket(
                domain: domain,
                domainEpoch: state.resetEpochs[domain, default: 0],
                generation: state.generation,
                slot: sink.map { .switched($0, key) } ?? .merged(state.generation)
            )
            guard let serialSink else { return (ticket, false) }
            // An empty queue marks a sink whose work is running.
            let waits = state.serial[serialSink] != nil
            state.serial[serialSink, default: []] += waits ? [Queued(ticket: ticket, work: work)] : []
            return (ticket, waits)
        }
        if !waits {
            launch(ticket, serializing: serialSink, work)
        }
    }

    @MainActor
    private func launch(
        _ ticket: Ticket,
        serializing serialSink: Int?,
        _ work: @escaping @MainActor @Sendable (Ticket) async -> Void
    ) {
        let activity = executor.map { _ in Activity() }
        let job: @MainActor @Sendable () async -> Void = { [weak self] in
            defer {
                if let serialSink {
                    self?.advance(serialSink)
                }
            }
            guard !Task.isCancelled, self?.begin(ticket) == true else { return }
            await work(ticket)
            self?.finish(ticket)
        }
        let task = Activity.$current.withValue(activity) { () -> Task<Void, Never> in
            Task(executorPreference: executor, operation: job)
        }
        let (accepted, replaced) = state.withLock { state in
            guard state.resetEpochs[ticket.domain, default: 0] == ticket.domainEpoch else {
                return (false, nil as Entry?)
            }
            return (
                true,
                state.running.updateValue(Entry(activity: activity, task: task, ticket: ticket), forKey: ticket.slot)
            )
        }
        replaced?.task?.cancel()
        if !accepted {
            task.cancel()
        }
    }

    /// Starts a serial sink's next queued work, or marks the sink idle.
    @MainActor
    private func advance(_ sink: Int) {
        let next = state.withLock { state -> Queued? in
            guard var queue = state.serial[sink] else { return nil }
            guard !queue.isEmpty else {
                state.serial[sink] = nil
                return nil
            }
            let next = queue.removeFirst()
            state.serial[sink] = queue
            return next
        }
        if let next {
            launch(next.ticket, serializing: sink, next.work)
        }
    }

    /// Keeps a completed effect's ticket valid until its scheduled feedback is consumed.
    package func retainDelivery(_ ticket: Ticket) -> Bool {
        state.withLock { state in
            guard state.running[ticket.slot]?.ticket.generation == ticket.generation else { return false }
            state.running[ticket.slot]?.pendingDeliveries += 1
            return true
        }
    }

    package func releaseDelivery(_ ticket: Ticket) {
        state.withLock { state in
            guard state.running[ticket.slot]?.ticket.generation == ticket.generation else { return }
            state.running[ticket.slot]?.pendingDeliveries -= 1
            if state.running[ticket.slot]?.pendingDeliveries == 0, state.running[ticket.slot]?.task == nil {
                state.running[ticket.slot] = nil
            }
        }
    }

    private func begin(_ ticket: Ticket) -> Bool {
        state.withLock { state in
            guard state.running[ticket.slot]?.ticket.generation == ticket.generation else { return false }
            state.running[ticket.slot]?.started = true
            return true
        }
    }

    private func finish(_ ticket: Ticket) {
        state.withLock { state in
            guard state.running[ticket.slot]?.ticket.generation == ticket.generation else { return }
            if state.running[ticket.slot]?.pendingDeliveries == 0 {
                state.running[ticket.slot] = nil
            } else {
                state.running[ticket.slot]?.task = nil
            }
        }
    }
}

/// A key that can be carried into an effect without erasing its Sendable conformance.
public protocol SendableHashable: Hashable, Sendable {}

private extension SendableHashable {
    var erased: AnyHashable {
        AnyHashable(self)
    }
}

@_spi(PipeRuntime)
public struct EffectKey<Value: Hashable & Sendable>: SendableHashable {
    private let value: Value

    public init(_ value: Value) {
        self.value = value
    }
}
