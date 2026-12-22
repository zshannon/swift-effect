import Dispatch
import Synchronization

/// Holds runnable off-actor jobs until the test drains them.
public final class StepExecutor: TaskExecutor {
    var hasRunnableJobs: Bool {
        jobs.withLock { $0?.isEmpty == false }
    }

    private let jobs = Mutex<[UnownedJob]?>([])

    public init() {}

    /// Runs queued jobs in FIFO order, including jobs enqueued during the drain.
    @discardableResult
    public func drain() -> Int {
        var count = 0
        while true {
            let batch = jobs.withLock { pending in
                guard let batch = pending else { return [UnownedJob]() }
                pending = []
                return batch
            }
            guard !batch.isEmpty else { return count }
            for job in batch {
                job.runSynchronously(on: asUnownedTaskExecutor())
            }
            count += batch.count
        }
    }

    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let queued = jobs.withLock { pending in
            guard pending != nil else { return false }
            pending?.append(job)
            return true
        }
        if !queued {
            runAfterClosing(job)
        }
    }

    /// Releases cancellation work when the test has stopped driving this executor.
    func close() {
        let pending = jobs.withLock { pending in
            defer { pending = nil }
            return pending ?? []
        }
        for job in pending {
            runAfterClosing(job)
        }
    }

    private func runAfterClosing(_ job: UnownedJob) {
        DispatchQueue.global().async {
            job.runSynchronously(on: self.asUnownedTaskExecutor())
        }
    }
}
