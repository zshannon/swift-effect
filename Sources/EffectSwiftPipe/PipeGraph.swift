import SwiftUI

/// Resolves writer dependencies once, then evaluates each stage at most once per turn.
@MainActor
struct PipeGraph<Frame: PipeFrame> {
    let effects: [(Int, EffectSink<Frame>)]
    let loops: [StageSpec<Frame>]
    let ordered: [StageSpec<Frame>]

    init(_ stages: [StageSpec<Frame>]) {
        effects = stages.enumerated().compactMap { index, stage in stage.effect.map { (index, $0) } }
        loops = stages.filter { $0.loop != nil }
        let values = stages.filter { $0.loop == nil && $0.effect == nil }
        var writers: [Int: Int] = [:]
        for (index, stage) in values.enumerated() {
            for write in stage.writes {
                precondition(writers.updateValue(index, forKey: write) == nil, "Two stages write signal \(write).")
            }
        }
        let upstream = values.map { stage in Set(stage.edges.compactMap { $0.isDelay ? nil : writers[$0.source] }) }
        var downstream = Array(repeating: [Int](), count: values.count)
        for (index, predecessors) in upstream.enumerated() {
            for predecessor in predecessors {
                downstream[predecessor].append(index)
            }
        }

        var remaining = upstream.map(\.count)
        var ready = Set(remaining.indices.filter { remaining[$0] == 0 })
        var order: [StageSpec<Frame>] = []
        while let next = ready.min() {
            ready.remove(next)
            order.append(values[next])
            for child in downstream[next] {
                remaining[child] -= 1
                if remaining[child] == 0 {
                    ready.insert(child)
                }
            }
        }
        precondition(order.count == values.count, "Pipe stages form an instantaneous cycle.")
        ordered = order
    }

    func capture(_ frame: Frame) -> Frame {
        ordered.reduce(frame) { frame, stage in stage.capture?(frame) ?? frame }
    }

    func evaluate(
        before: Frame,
        turn: PipeTurn<Frame>
    ) -> (animations: [Int: Animation], frame: Frame) {
        var animations: [Int: Animation] = [:]
        var frame = turn.frame
        for stage in ordered {
            guard let evaluate = stage.evaluate else { continue }
            let wakes = turn.number == 0 ? stage.mount : stage.edges.contains { $0.wakes(before, frame) }
            guard wakes else { continue }
            let snapshot = PipeTurn(frame: frame, now: turn.now, number: turn.number)
            frame = evaluate(snapshot)
            if let animation = stage.outputAnimation?(frame, snapshot), let id = stage.writes.first {
                animations[id] = animation
            }
        }
        return (animations, frame)
    }

    func initialize() -> Frame {
        ordered.reduce(Frame()) { frame, stage in stage.initialize?(frame) ?? frame }
    }
}
