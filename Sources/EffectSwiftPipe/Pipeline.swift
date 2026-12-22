import EffectSwiftCore
import SwiftUI

@MainActor
public protocol Pipeline {
    func stages<Frame: PipeFrame>(for _: Frame.Type) -> [StageSpec<Frame>]
}

@MainActor
public struct PipelineGroup: Pipeline {
    fileprivate let children: [any Pipeline]

    public func stages<Frame: PipeFrame>(for type: Frame.Type) -> [StageSpec<Frame>] {
        children.flatMap { $0.stages(for: type) }
    }
}

@MainActor
@resultBuilder
public enum PipelineBuilder {
    public static func buildBlock(_ parts: PipelineGroup...) -> PipelineGroup {
        PipelineGroup(children: parts.flatMap(\.children))
    }

    public static func buildEither(first part: PipelineGroup) -> PipelineGroup {
        part
    }

    public static func buildEither(second part: PipelineGroup) -> PipelineGroup {
        part
    }

    public static func buildExpression(_ part: some Pipeline) -> PipelineGroup {
        PipelineGroup(children: [part])
    }

    public static func buildOptional(_ part: PipelineGroup?) -> PipelineGroup {
        part ?? PipelineGroup(children: [])
    }
}

@MainActor
public struct StageSpec<Frame: PipeFrame>: Pipeline {
    var capture: ((Frame) -> Frame)?
    var edges: [PipeEdge<Frame>] = []
    var effect: EffectSink<Frame>?
    var evaluate: ((PipeTurn<Frame>) -> Frame)?
    var initialize: ((Frame) -> Frame)?
    var loop: ((PipeTurn<Frame>) -> PipeCommand<Frame>?)?
    var mount = false
    var outputAnimation: ((Frame, PipeTurn<Frame>) -> Animation?)?
    var writes: [Int] = []

    public func stages<Requested: PipeFrame>(for _: Requested.Type) -> [StageSpec<Requested>] {
        guard let stage = self as? StageSpec<Requested> else {
            preconditionFailure("A pipeline can only contain stages from its own frame.")
        }
        return [stage]
    }
}

struct EffectSink<Frame: PipeFrame> {
    let dispatch: @MainActor (EffectDispatch<Frame>) -> Void
    let reset: EventSlot<Frame, Void>?
}

struct EffectDispatch<Frame: PipeFrame> {
    let before: Frame
    let context: EffectSwiftCore.EffectContext
    let feedback: @MainActor @Sendable (PipeCommand<Frame>, EffectSwiftCore.EffectRunner.Ticket) -> Void
    let runner: EffectSwiftCore.EffectRunner
    let slot: Int
    let turn: PipeTurn<Frame>
}
