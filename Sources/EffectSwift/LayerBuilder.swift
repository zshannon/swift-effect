@resultBuilder
public enum LayerBuilder {
    public static func buildArray(_ contexts: [EffectContext]) -> EffectContext {
        contexts.reduce(EffectContext()) { $0.merging($1) }
    }

    public static func buildBlock(_ contexts: EffectContext...) -> EffectContext {
        buildArray(contexts)
    }

    public static func buildEither(first context: EffectContext) -> EffectContext {
        context
    }

    public static func buildEither(second context: EffectContext) -> EffectContext {
        context
    }

    public static func buildExpression(_ layer: some EffectLayer) -> EffectContext {
        EffectContext([AnyEffectLayer(layer)])
    }

    public static func buildExpression(_ context: EffectContext) -> EffectContext {
        context
    }

    public static func buildOptional(_ context: EffectContext?) -> EffectContext {
        context ?? EffectContext()
    }
}
