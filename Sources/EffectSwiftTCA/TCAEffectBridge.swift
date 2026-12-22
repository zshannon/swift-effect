import ComposableArchitecture
import EffectSwift

public extension Effect {
    /// Runs an effect and its error handler with the store's service layers.
    static func runEffect(
        catch handler: (@Sendable (_ error: any Error, _ send: Send<Action>) async -> Void)? = nil,
        operation: @escaping @Sendable (_ send: Send<Action>) async throws -> Void
    ) -> Self {
        @Dependency(\.effectContext) var effectContext
        let context = effectContext
        let boundOperation: @Sendable (Send<Action>) async throws -> Void = { send in
            try await EffectContext.$current.withValue(context) { try await operation(send) }
        }
        guard let handler else { return .run(operation: boundOperation) }
        return .run(operation: boundOperation) { error, send in
            await EffectContext.$current.withValue(context) { await handler(error, send) }
        }
    }
}
