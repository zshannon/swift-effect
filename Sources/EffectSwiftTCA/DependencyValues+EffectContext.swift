import ComposableArchitecture
import EffectSwift

public extension DependencyValues {
    /// The service layers configured when the root Store or TestStore is built.
    var effectContext: EffectContext {
        self[EffectContextKey.self]
    }

    /// Installs the service layers in a root Store or TestStore's dependency configuration.
    mutating func bootstrapEffectContext(_ context: EffectContext) {
        self[EffectContextKey.self] = context
    }
}

private enum EffectContextKey: DependencyKey {
    static var liveValue: EffectContext {
        EffectContext()
    }

    static var testValue: EffectContext {
        EffectContext()
    }
}
