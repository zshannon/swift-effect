public enum EffectFault {
    public static func missing(_ service: String) -> Never {
        preconditionFailure("No layer provides `\(service)` in this effect context.")
    }

    public static func unimplemented(_ requirement: String, in layer: String, label: String) -> Never {
        preconditionFailure("`\(requirement)` was called on `\(layer)` without a `\(label):` implementation.")
    }
}
