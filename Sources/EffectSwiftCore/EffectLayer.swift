public protocol EffectLayer: Sendable {
    associatedtype Service
    var asService: Service { get }
}

/// A layer whose calls can be captured by a typed recorder.
public protocol RecordableLayer: EffectLayer {
    associatedtype Call: Equatable & Sendable

    static func recording(_ record: @escaping @Sendable (Call) -> Void) -> Self
}

public struct AnyEffectLayer: Sendable {
    let layer: any EffectLayer
    let serviceID: ObjectIdentifier

    public init<Layer: EffectLayer>(_ layer: Layer) {
        self.layer = layer
        serviceID = ObjectIdentifier(Layer.Service.self)
    }
}
