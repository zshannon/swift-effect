public struct PipeTurn<Frame: PipeFrame>: Sendable {
    public let frame: Frame
    public let now: ContinuousClock.Instant
    public let number: UInt64

    public init(frame: Frame, now: ContinuousClock.Instant, number: UInt64) {
        self.frame = frame
        self.now = now
        self.number = number
    }
}
