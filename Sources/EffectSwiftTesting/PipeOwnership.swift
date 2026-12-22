import EffectSwift

/// One stateful stage of a pipe's frame and the concept it says it owns.
public struct PipeOwnershipRow: Equatable, Sendable {
    public let name: String
    public let owns: String

    public init(name: String, owns: String) {
        self.name = name
        self.owns = owns
    }
}

/// The frame's stages that say what they own. Fields @Pipe keeps for itself start with `_`.
@MainActor
public func pipeOwnershipRows(_ frame: some PipeFrame, prefix: String) -> [PipeOwnershipRow] {
    Mirror(reflecting: frame).children.compactMap { name, field in
        guard let name, !name.hasPrefix("_"),
              let stage = Mirror(reflecting: field).children.first?.value as? any PipeStageOwnership
        else { return nil }
        return PipeOwnershipRow(name: "\(prefix).\(name)", owns: stage.owns)
    }
}
