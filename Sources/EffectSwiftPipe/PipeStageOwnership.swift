/// A pipeline stage's state, which says the one concept the stage owns.
@MainActor
public protocol PipeStageOwnership {
    var owns: String { get }
}
