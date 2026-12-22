public struct PipeWiring<Frame: PipeFrame>: Sendable {
    let loops: [Int: [PipeEdge<Frame>]]
    let stages: [Int: [PipeEdge<Frame>]]

    package let events: [(name: String, emitted: @Sendable (Frame) -> Bool)]
    package let outputNames: [Int: String]

    public init(
        events: [(name: String, emitted: @Sendable (Frame) -> Bool)] = [],
        loops: [Int: [PipeEdge<Frame>]] = [:],
        outputNames: [Int: String] = [:],
        stages: [Int: [PipeEdge<Frame>]] = [:]
    ) {
        self.events = events
        self.loops = loops
        self.outputNames = outputNames
        self.stages = stages
    }
}
