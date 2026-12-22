import SwiftUI

private enum EffectContextKey: EnvironmentKey {
    static let defaultValue = EffectContext()
}

extension EnvironmentValues {
    var effectContext: EffectContext {
        get { self[EffectContextKey.self] }
        set { self[EffectContextKey.self] = newValue }
    }
}

public extension View {
    /// Supplies services to descendant pipes from an App, Scene, preview, or test root.
    func provide(@LayerBuilder _ layers: () -> EffectContext) -> some View {
        let provided = layers()
        return transformEnvironment(\.effectContext) { $0 = $0.merging(provided) }
    }
}
