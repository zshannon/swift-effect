import Synchronization

/// Owns acquired resources until the enclosing operation returns or throws.
public final class Scope: Sendable {
    private typealias Release = @Sendable () async throws -> Void

    private struct State {
        var closed = false
        var releases: [Release] = []
    }

    private let state = Mutex(State())

    fileprivate init() {}

    public func acquire<Resource: Sendable>(
        _ open: @Sendable () async throws -> Resource,
        release: @escaping @Sendable (Resource) async throws -> Void
    ) async throws -> Resource {
        let resource = try await open()
        let cleanup: Release = { try await release(resource) }
        let registered = state.withLock { state in
            guard !state.closed else { return false }
            state.releases.append(cleanup)
            return true
        }
        guard registered else {
            _ = await Self.cleanup([cleanup], shield: .automatic)
            throw ScopeClosedError()
        }
        return resource
    }

    fileprivate nonisolated(nonsending) func close(shield: ScopeShield) async -> [any Error] {
        let releases = state.withLock { state in
            state.closed = true
            let releases = state.releases
            state.releases = []
            return releases
        }
        return await Self.cleanup(releases, shield: shield)
    }

    private nonisolated(nonsending) static func cleanup(
        _ releases: [Release],
        shield: ScopeShield
    ) async -> [any Error] {
        guard !releases.isEmpty else { return [] }
        if shield == .automatic, #available(iOS 27, macOS 27, *) {
            return await withTaskCancellationShield { await drain(releases) }
        }
        return await Task { await drain(releases) }.value
    }

    private nonisolated(nonsending) static func drain(_ releases: [Release]) async -> [any Error] {
        var errors: [any Error] = []
        for release in releases.reversed() {
            do {
                try await release()
            } catch {
                errors.append(error)
            }
        }
        return errors
    }
}

public struct ScopeClosedError: Error {}

/// Release errors in cleanup order, most recently acquired resource first.
public struct ScopeCleanupError: Error {
    public let errors: [any Error]
}

@_spi(Testing)
public enum ScopeShield: Sendable {
    case automatic
    case task
}

public nonisolated(nonsending) func withScope<Result>(
    _ operation: nonisolated(nonsending) (Scope) async throws -> Result
) async throws -> Result {
    try await withScope(shield: .automatic, operation)
}

@_spi(Testing)
public nonisolated(nonsending) func withScope<Result>(
    shield: ScopeShield,
    _ operation: nonisolated(nonsending) (Scope) async throws -> Result
) async throws -> Result {
    let scope = Scope()
    let result: Result
    do {
        result = try await operation(scope)
    } catch {
        _ = await scope.close(shield: shield)
        throw error
    }
    let errors = await scope.close(shield: shield)
    guard let first = errors.first else { return result }
    throw errors.count == 1 ? first : ScopeCleanupError(errors: errors)
}
