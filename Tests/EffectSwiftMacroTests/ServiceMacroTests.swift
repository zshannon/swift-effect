import EffectSwift
import EffectSwiftMacroCore
import MacroTesting
import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import Synchronization
import Testing

private enum ImpactStyle: Equatable, Sendable {
    case soft
}

@Service
private protocol Haptics: Sendable {
    func impact(_ style: ImpactStyle) async
}

@Service
private protocol CallbackService: Sendable {
    func run(_ callback: @escaping @Sendable () -> Void)
    func save(_ value: any Sendable)
}

private final class NonEquatablePayload: Sendable {}

@Service(recordable: false)
private protocol PayloadService: Sendable {
    func save(_ value: NonEquatablePayload)
}

@Service
private protocol Audit: Sendable {
    func append(_ value: Int) async
    func append(named value: String) async
    func flush()
}

@Service
private protocol Catalog: Sendable {
    var count: Int { get }
    func item(at index: Int) async throws(CatalogFailure) -> String
}

private enum CatalogFailure: Error { case missing }

@Layer(for: Catalog.self)
private struct LiveCatalog: Catalog {
    var count: Int {
        1
    }

    func item(at index: Int) async throws(CatalogFailure) -> String {
        guard index == 0 else { throw .missing }
        return "entry"
    }
}

@Effect
private func catalogCount() async -> Int {
    await use(Catalog.self).count
}

@Suite(.macros(["Service": ServiceMacro.self, "Layer": LayerMacro.self, "Effect": EffectMacro.self]))
struct ServiceMacroTests {
    @Test
    func recordingAndOverloadLabels() async {
        let calls = Mutex<[AuditLayer.Call]>([])
        let recorder = AuditLayer.recording { call in calls.withLock { $0.append(call) } }
        await recorder.append(42)
        await recorder.append(named: "entry")
        recorder.flush()
        #expect(calls.withLock { $0 } == [.append(42), .appendNamed("entry"), .flush])
        #expect(AuditLayer.requirements == [
            "append": "append(_:)",
            "appendNamed": "append(named:)",
            "flush": "flush()",
        ])
    }

    @Test
    func typedThrowsAndRootContext() async throws {
        let context = EffectContext().providing(LiveCatalog())
        let stub = CatalogLayer(count: { 2 }, item: { _ in "stub" })
        try await EffectContext.$current.withValue(context) {
            #expect(await catalogCount() == 1)
            let item = try await use(Catalog.self).item(at: 0)
            #expect(item == "entry")
            await EffectContext.$current.withValue(context.providing(stub)) {
                #expect(await catalogCount() == 2)
            }
        }
    }

    @Test
    func effectIsUnrewritten() {
        assertMacro {
            """
            @Effect
            func calculate() async -> Int { 42 }
            """
        } expansion: {
            """
            func calculate() async -> Int { 42 }
            """
        }
    }

    @Test
    func missingSendableDiagnostic() {
        assertMacro {
            """
            @Service
            protocol Client {}
            """
        } diagnostics: {
            """
            @Service
            protocol Client {}
                     ┬─────
                     ╰─ 🛑 @Service protocols must inherit Sendable.
            """
        }
    }
}

extension ServiceMacroTests {
    @Test(arguments: [
        ("notProtocol", "@Service struct Wrong {}"),
        ("associatedType", "@Service protocol Wrong: Sendable { associatedtype Value }"),
        ("initializer", "@Service protocol Wrong: Sendable { init() }"),
        ("subscript", "@Service protocol Wrong: Sendable { subscript(index: Int) -> Int { get } }"),
        ("setter", "@Service protocol Wrong: Sendable { var value: Int { get set } }"),
        ("generic", "@Service protocol Wrong: Sendable { func use<T>(_ value: T) }"),
        ("some", "@Service protocol Wrong: Sendable { func use(_ value: some Sendable) }"),
        ("selfRequirement", "@Service protocol Wrong: Sendable { func use(_ value: Self) }"),
        ("mutating", "@Service protocol Wrong: Sendable { mutating func use() }"),
        ("static", "@Service protocol Wrong: Sendable { static func use() }"),
        ("overload", "@Service protocol Wrong: Sendable { func use(_ int: Int); func use(_ str: String) }"),
    ])
    func rejectsUnsupportedRequirements(id: String, source: String) throws {
        let declaration = try #require(Parser.parse(source: source).statements.first?.item.as(DeclSyntax.self))
        let group = try #require(declaration.asProtocol(DeclGroupSyntax.self))
        let attribute = try #require(group.attributes.first?.as(AttributeSyntax.self))
        let context = BasicMacroExpansionContext()
        let peers = try ServiceMacro.expansion(of: attribute, providingPeersOf: declaration, in: context)
        #expect(peers.isEmpty)
        #expect(context.diagnostics.map(\.diagnosticID) == [MessageID(domain: "EffectSwift", id: id)])
    }

    @Test(arguments: [
        ("notAsync", "@Effect func work() {}"),
        ("task", "@Effect func work() async { Task {} }"),
        ("task", "@Effect func work() async { Task.detached {} }"),
        ("task", "@Effect func work() async { Task.immediate {} }"),
        ("task", "@Effect func work() async { _Concurrency.Task<Void, Never> {} }"),
        ("sleep", "@Effect func work() async { try await Task<Never, Never>.sleep(for: .seconds(1)) }"),
        ("escapingScheduler", "@Effect func work() async { Timer.publish(every: 1, on: .main, in: .default) }"),
    ])
    func rejectsUnstructuredEffects(id: String, source: String) throws {
        let function = try #require(Parser.parse(source: source).statements.first?.item.as(FunctionDeclSyntax.self))
        let attribute = try #require(function.attributes.first?.as(AttributeSyntax.self))
        let context = BasicMacroExpansionContext()
        _ = try EffectMacro.expansion(of: attribute, providingPeersOf: function, in: context)
        #expect(context.diagnostics.map(\.diagnosticID) == [MessageID(domain: "EffectSwift", id: id)])
    }

    @Test
    func openLayerPublishesItsWitness() {
        assertMacro {
            """
            @Layer(for: Client.self)
            open class Live: Client {}
            """
        } expansion: {
            """
            open class Live: Client {}

            extension Live: EffectLayer {
                public typealias Service = any Client
                public var asService: any Client {
                    self
                }
            }
            """
        }
    }

    @Test
    func layerUsesAnExistentialServiceWitness() {
        assertMacro {
            """
            @Layer(for: Client.self)
            struct Live: Client {}
            """
        } expansion: {
            """
            struct Live: Client {}

            extension Live: EffectLayer {
                typealias Service = any Client
                var asService: any Client {
                    self
                }
            }
            """
        }
    }
}

extension ServiceMacroTests {
    @Test
    func serviceExpansionRecordsCallsAndPublishesRequirementMetadata() {
        assertMacro {
            """
            @Service
            protocol Client: Sendable {
                func ping()
            }
            """
        } expansion: {
            """
            protocol Client: Sendable {
                func ping()
            }

            struct ClientLayer: Client, RecordableLayer {
                typealias Service = any Client
                var asService: any Client {
                    self
                }
                static let requirements: [String: String] = ["ping": "ping()"]
                static let service = "Client"
                private let _ping: (@Sendable () -> Void)?

                init(`ping`: (@Sendable () -> Void)? = nil) {
                    self._ping = `ping`
                }

                func ping() {
                    guard let _ping else {
                        EffectFault.unimplemented("Client.ping()", in: "ClientLayer", label: "ping")
                    }
                    return _ping()
                }

                enum Call: Equatable, Sendable {
                case `ping`
                }
                static func recording(_ record: @escaping @Sendable (Call) -> Void) -> Self {
                    Self(ping: {
                        record(.`ping`)
                    })
                }
            }
            """
        }
    }
}

extension ServiceMacroTests {
    @Test
    func nominalPayloadRecordsAndIneligibleServicesStillProvideClosures() async {
        let impacts = Mutex<[HapticsLayer.Call]>([])
        let haptics = HapticsLayer.recording { call in impacts.withLock { $0.append(call) } }
        await haptics.impact(.soft)
        #expect(impacts.withLock { $0 } == [.impact(.soft)])

        let received = Mutex(0)
        let callbacks = CallbackServiceLayer(
            run: { $0() },
            save: { value in received.withLock { $0 += (value as? Int) ?? 0 } }
        )
        callbacks.run { received.withLock { $0 += 1 } }
        callbacks.save(2)
        let payloads = PayloadServiceLayer(save: { _ in received.withLock { $0 += 4 } })
        payloads.save(NonEquatablePayload())
        #expect(received.withLock { $0 } == 7)
    }

    @Test(arguments: [
        ("@Service", true, "func use(_ value: ImpactStyle)"),
        ("@Service(recordable: true)", true, "func use(_ value: [ImpactStyle?])"),
        ("@Service(recordable: false)", false, "func use(_ value: ImpactStyle)"),
        ("@Service", false, "func use(_ value: @escaping @Sendable () -> Void)"),
        ("@Service", false, "func use(_ value: (@Sendable () -> Void)?)"),
        ("@Service", false, "func use(_ value: any Sendable)"),
        ("@Service", false, "func use(_ value: [Any])"),
        ("@Service", false, "func use() throws"),
        ("@Service", false, "var value: Int { get }"),
        ("@Service", false, "func use() -> ImpactStyle"),
    ])
    func synthesizesRecordingForEligibleRequirements(attribute: String, records: Bool, requirement: String) throws {
        let source = "\(attribute) public protocol Client: Sendable { \(requirement) }"
        let declaration = try #require(Parser.parse(source: source).statements.first?.item.as(ProtocolDeclSyntax.self))
        let attribute = try #require(declaration.attributes.first?.as(AttributeSyntax.self))
        let context = BasicMacroExpansionContext()
        let peers = try ServiceMacro.expansion(of: attribute, providingPeersOf: declaration, in: context)
        let layer = try #require(peers.first?.as(StructDeclSyntax.self))
        #expect(context.diagnostics.isEmpty)
        #expect(layer.inheritanceClause?.inheritedTypes.last?.type
            .trimmedDescription == (records ? "RecordableLayer" : "EffectLayer"))
        #expect(layer.memberBlock.members.contains { $0.decl.as(EnumDeclSyntax.self)?.name.text == "Call" } == records)
        #expect(layer.memberBlock.members
            .contains { $0.decl.as(FunctionDeclSyntax.self)?.name.text == "recording" } == records)
    }
}
