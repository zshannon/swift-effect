/// An immutable service table inherited by tasks within an effect.
public struct EffectContext: Sendable {
    @TaskLocal public static var current = EffectContext()

    private let layers: [ObjectIdentifier: AnyEffectLayer]

    public init(_ layers: [AnyEffectLayer] = []) {
        self.layers = Dictionary(layers.map { ($0.serviceID, $0) }, uniquingKeysWith: { _, last in last })
    }

    private init(layers: [ObjectIdentifier: AnyEffectLayer]) {
        self.layers = layers
    }

    public func merging(_ other: EffectContext) -> EffectContext {
        EffectContext(layers: layers.merging(other.layers) { _, last in last })
    }

    public func providing(_ layer: some EffectLayer) -> EffectContext {
        merging(EffectContext([AnyEffectLayer(layer)]))
    }

    @_spi(PipeRuntime)
    public func time() -> any Time {
        service((any Time).self) ?? LiveTime()
    }

    fileprivate func service<Service>(_ type: Service.Type) -> Service? {
        layers[ObjectIdentifier(type)]?.layer.asService as? Service
    }
}

public nonisolated(nonsending) func use<Service>(_ type: Service.Type) async -> Service {
    if let service = EffectContext.current.service(type) {
        return service
    }
    EffectFault.missing(String(reflecting: type))
}
