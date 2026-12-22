import ComposableArchitecture
import EffectSwift
import EffectSwiftTCA
import EffectSwiftTesting
import Foundation
import Testing

private enum ImpactStyle: Equatable, Sendable {
    case handled
    case requested(Int)
}

@Service
private protocol Haptics: Sendable {
    func impact(_ style: ImpactStyle) async
}

@Service
private protocol Identifiers: Sendable {
    func next() -> UUID
}

@Layer(for: Identifiers.self)
private struct ResolvedIdentifiers: Identifiers {
    private let generator: UUIDGenerator

    init(dependencies: DependencyValues) {
        generator = dependencies.uuid
    }

    func next() -> UUID {
        generator()
    }
}

@Layer(for: Identifiers.self)
private struct RetainedIdentifiers: Identifiers {
    @Dependency(\.uuid) private var uuid

    func next() -> UUID {
        uuid()
    }
}

@Layer(for: Identifiers.self)
private actor ActorIdentifiers: Identifiers {
    nonisolated func next() -> UUID {
        UUID(27)
    }
}

private enum Failure: Error {
    case example
}

@Reducer
private struct Feature {
    @ObservableState
    struct State: Equatable {
        var answer: Int?
    }

    enum Action {
        case answered(Int)
        case tapped(Int)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .answered(answer):
                state.answer = answer
                return .none
            case let .tapped(value):
                return .runEffect(catch: { error, send in
                    await use(Haptics.self).impact(.handled)
                    await send(.answered(error is Failure ? value : -1))
                }) { _ in
                    await use(Haptics.self).impact(.requested(value))
                    throw Failure.example
                }
            }
        }
    }
}

@Reducer
private struct IdentifierFeature {
    @ObservableState
    struct State: Equatable {
        var identifiers: [UUID] = []
    }

    enum Action {
        case generate
        case generated([UUID])
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .generate:
                return .runEffect { send in
                    let service = await use(Identifiers.self)
                    await send(.generated([service.next(), service.next()]))
                }
            case let .generated(identifiers):
                state.identifiers = identifiers
                return .none
            }
        }
    }
}

@MainActor
struct EffectSwiftTCATests {
    @Test(arguments: 0 ..< 16)
    func parallelTestStoresBindRootServicesAroundOperationAndCatch(_ value: Int) async {
        let calls = Recording<HapticsLayer.Call>()
        let store = TestStore(initialState: Feature.State()) {
            Feature()
        } withDependencies: {
            $0.bootstrapEffectContext(EffectContext().providing(HapticsLayer.recording(into: calls)))
        }

        await store.send(.tapped(value))
        await store.receive(\.answered) { $0.answer = value }
        #expect(calls.values == [.impact(.requested(value)), .impact(.handled)])
    }

    @Test
    func liveStoreBindsRootServices() async {
        let calls = Recording<HapticsLayer.Call>()
        let store = Store(initialState: Feature.State()) {
            Feature()
        } withDependencies: {
            $0.bootstrapEffectContext(EffectContext().providing(HapticsLayer.recording(into: calls)))
        }

        await store.send(.tapped(42)).finish()
        #expect(store.answer == 42)
        #expect(calls.values == [.impact(.requested(42)), .impact(.handled)])
    }

    @Test
    func storeBootstrapResolvesTheOverridesSetInItsDependencyClosure() async {
        let store = Store(initialState: IdentifierFeature.State()) {
            IdentifierFeature()
        } withDependencies: {
            $0.uuid = .incrementing
            $0.bootstrapEffectContext(EffectContext().providing(ResolvedIdentifiers(dependencies: $0)))
        }

        await store.send(.generate).finish()
        #expect(store.identifiers == [UUID(0), UUID(1)])
    }

    @Test
    func anActorCanSupplyANonisolatedServiceWitness() {
        #expect(ActorIdentifiers().asService is ActorIdentifiers)
    }

    @Test
    func resolvingADependencyInInitPreservesItsValueAcrossOverrides() async {
        var dependencies = DependencyValues()
        dependencies.uuid = .incrementing
        let resolved = ResolvedIdentifiers(dependencies: dependencies)
        let retained = RetainedIdentifiers()
        let later = UUID(42)

        let (kept, followed) = await withDependencies {
            $0.uuid = .constant(later)
        } operation: {
            let kept = await EffectContext.$current.withValue(EffectContext().providing(resolved)) {
                [await use(Identifiers.self).next(), await use(Identifiers.self).next()]
            }
            let followed = await EffectContext.$current.withValue(EffectContext().providing(retained)) {
                await use(Identifiers.self).next()
            }
            return (kept, followed)
        }

        #expect(kept == [UUID(0), UUID(1)])
        #expect(followed == later)
    }
}
