public protocol TurnSnapshot<Frame>: Sendable {
    associatedtype Frame: PipeFrame

    init(turn: PipeTurn<Frame>)
}

public protocol EffectTurnSnapshot<Frame>: Sendable {
    associatedtype Frame: PipeFrame

    init(turn: PipeTurn<Frame>)
}
