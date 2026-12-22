/// Set recordable to false when a method payload cannot synthesize an Equatable, Sendable call.
@attached(peer, names: suffixed(Layer))
public macro Service(recordable: Bool = true) = #externalMacro(module: "EffectSwiftMacros", type: "ServiceMacro")

@attached(extension, conformances: EffectLayer, names: named(Service), named(asService))
public macro Layer<Service>(for service: Service.Type) = #externalMacro(module: "EffectSwiftMacros", type: "LayerMacro")

@attached(peer)
public macro Effect() = #externalMacro(module: "EffectSwiftMacros", type: "EffectMacro")
