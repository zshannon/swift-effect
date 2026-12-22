import EffectSwift
import SwiftUI

/// The name of a transient signal emitted in a committed turn.
public struct PipeEventRecord: Equatable, Sendable {
    public let name: String

    public init(name: String) {
        self.name = name
    }
}

/// The committed output values, animated changes, and event occurrences for one turn.
public struct PipeTurnRecord<Pipe: PipeRoot>: Equatable, Sendable {
    public let animations: [String: Animation]
    public let events: [PipeEventRecord]
    public let values: Pipe.Outputs.Values

    public init(animations: [String: Animation] = [:], events: [PipeEventRecord] = [], values: Pipe.Outputs.Values) {
        self.animations = animations
        self.events = events
        self.values = values
    }
}
