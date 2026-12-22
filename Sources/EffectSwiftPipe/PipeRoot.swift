import SwiftUI

@MainActor
public protocol PipeRoot {
    associatedtype Body: Pipeline
    associatedtype EffectSnapshot: EffectTurnSnapshot<Frame>
    associatedtype Frame: PipeFrame
    associatedtype Inputs: PipeAddressSpace
    associatedtype Outputs: PipeOutputs<Frame>
    associatedtype Signals: PipeAddressSpace
    associatedtype Snapshot: TurnSnapshot<Frame>

    var body: Body { get }

    static var wiring: PipeWiring<Frame> { get }
}

public protocol DefaultPipe: PipeRoot {
    init()
}

public protocol PipeAddressSpace {
    init()
}

@MainActor
public protocol PipeOutputs<Frame>: AnyObject {
    associatedtype Frame: PipeFrame
    associatedtype Values: Equatable & Sendable

    init(frame: Frame)

    func publish(animations: [Int: Animation], frame: Frame)
    func snapshot() -> Values
}
