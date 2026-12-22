@Service
public protocol Time: Sendable {
    var now: ContinuousClock.Instant { get }

    func sleep(for duration: Duration) async throws
}

@Layer(for: Time.self)
public struct LiveTime: Time {
    public var now: ContinuousClock.Instant {
        .now
    }

    public init() {}

    public func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}
