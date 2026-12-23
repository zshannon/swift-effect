#if os(macOS)
    import Foundation
    import SwiftParser
    import SwiftSyntax

    struct Site: Hashable, Codable {
        let coordinate: Coordinate
        let file: String
    }

    struct ErrorAtom: Hashable {
        var enumCase: Symbol? = nil
        var name: String {
            type?.name ?? "any Error"
        }

        static let opaque = Self(type: nil)
        let type: Symbol?
    }

    struct ErrorFilter {
        var all = false
        var cases: Set<String> = []
        var types: Set<String> = []

        func keeps(_ atom: ErrorAtom) -> Bool {
            !all && !types.contains(atom.type?.usr ?? "") && !cases.contains(atom.enumCase?.usr ?? "")
        }
    }

    struct ErrorFlow {
        var filter = ErrorFilter()
        var forced = false
        var tried = false
    }

    struct CallSite {
        var awaited = false
        var discarded = false
        var flow = ErrorFlow()
        /// Recorded from the index without a call expression: an operator, accessor,
        /// literal, iterator, interpolation, or a function used as a value.
        var implicit = false
        var livePipe = false
        var misplacedProvide = false
        let occurrence: Occurrence
        var providers: [Provider] = []
        var service: Symbol? = nil
        var serviceOrigin: Site? = nil
        let site: Site
        let spelling: String
        var testPipe = false
        var throwingTask = false
        /// The types spelled in a constructor's generic argument clause, or nil without one.
        var typeArguments: Set<Symbol>? = nil
        var use: Symbol? = nil
        var view: Symbol? = nil
    }

    struct ReadSite {
        var discarded = false
        let occurrence: Occurrence
        var providers: [Provider] = []
        let site: Site
        let spelling: String
    }

    struct Provider: Hashable {
        let labels: Set<String>
        let layer: String
        var recording = false
        var references: [String: String] = [:]
    }

    struct ValueStorage {
        let mutable: Bool
        let shared: Bool
        let types: Set<Symbol>
    }

    /// A call through a closure value rather than a declared function.
    struct ValueCall {
        let flow: ErrorFlow
        /// The variable, parameter, or property holding the closure; nil for a literal invoked in place.
        let holder: Symbol?
        let site: Site
        let spelling: String
    }

    /// A closure passed to a call, which may keep and run it later.
    struct ClosureArgument {
        let callee: Symbol
        let site: Site
        let spelling: String
        /// The function, or the variable, parameter, or property holding the closure;
        /// nil for a closure literal.
        var value: Symbol? = nil
        /// Whether the argument is the result of calling `value`.
        var valueIsResult = false
    }

    final class Scope {
        var boundary = false
        var calls: [CallSite] = []
        var canThrowTask = false
        var children: [Scope] = []
        var closureArguments: [ClosureArgument] = []
        var comparedTypes: Set<Symbol> = []
        var containsTry = false
        var contract: Set<ErrorAtom>?
        /// A Task.detached operation does not inherit task-local service layers.
        var detached = false
        var effect = false
        var forcedTries: [(site: Site, spelling: String)] = []
        let id: String
        var isAsync = false
        var isOpaque = false
        var locals: [String: (symbol: Symbol, site: Site)] = [:]
        var mountWrites: [Site] = []
        let name: String
        /// Throwing operations that no summary describes, such as `for try await`.
        var opaqueThrows: [(site: Site, filter: ErrorFilter)] = []
        let owner: Symbol?
        var permitsImplicitReturn = false
        var pipe = false
        var providerWrites: [(Provider, Site)] = []
        var range: Range<Int> = 0 ..< 0
        var reads: [ReadSite] = []
        var referenceCaptures: [ReadSite] = []
        var returnsEffect = false
        var root = false
        var semanticName = ""
        let site: Site
        var skipFromParent = false
        var snapshotEscapes: [Site] = []
        var stage: String?
        /// A stored instance property's default value, evaluated by every initializer.
        var storedInitializer = false
        var throwsClause = false
        var throwsHere: [(ErrorAtom, ErrorFilter)] = []
        var types: Set<Symbol> = []
        var unresolved: [(Site, String)] = []
        var valueCalls: [ValueCall] = []

        init(id: String, name: String, owner: Symbol?, site: Site) {
            self.id = id
            self.name = name
            self.owner = owner
            self.site = site
        }
    }

    struct Witness {
        let implementation: Symbol
        let owner: Symbol
        let requirement: Symbol
    }

    struct PipeStateMount {
        let name: String
        let owner: String
        let site: Site
        /// The types spelled in the mounted pipe's generic argument clause, or nil without one.
        let typeArguments: Set<Symbol>?
        let types: Set<Symbol>
    }

    final class Graph {
        var accessors: [String: String] = [:]
        var containment: [Site: (message: String, chain: [String])] = [:]
        var declaringOccurrence: [String: Occurrence] = [:]
        var deinits: [String: String] = [:]
        var enumCaseOwners: [String: Symbol] = [:]
        var enumCases: [String: Set<Symbol>] = [:]
        var erasedViews: Set<String> = []
        var errorFindings: [Site: (message: String, chain: [String])] = [:]
        var extensions: [String: String] = [:]
        var fields: [String: Set<Symbol>] = [:]
        /// Variables, parameters, and properties declared with a function type or a closure
        /// value, and functions that return one.
        var functionValues: Set<String> = []
        /// Generic parameters declared by analyzed types and functions.
        var genericParameters: Set<String> = []
        var initializers: [String: [String]] = [:]
        var labels: [String: [String: String]] = [:]
        var layerService: [String: String] = [:]
        var modules: [String: String] = [:]
        var mounts: [String: Set<String>] = [:]
        var nominal: [String: Symbol] = [:]
        var nonOptionalWitnesses: Set<String> = []
        /// The willSet and didSet scopes a write to a stored instance property runs.
        var observers: [String: [String]] = [:]
        var overriders: [String: Set<String>] = [:]
        var owners: [String: String] = [:]
        var pipeStates: [PipeStateMount] = []
        var pipes: [String: String] = [:]
        var providerProperties: [String: Provider] = [:]
        var reducerTypes: Set<String> = []
        var reducers: [String: String] = [:]
        var relCalls = 0
        var representables: Set<String> = []
        var requirements: [String: String] = [:]
        var resolvedCalls = 0
        var resultTypes: [String: Set<Symbol>] = [:]
        var scopes: [String: Scope] = [:]
        var serviceSymbols: [String: Symbol] = [:]
        var signals: [String: Symbol] = [:]
        var snapshots: Set<String> = []
        var storage: [String: ValueStorage] = [:]
        var storedProperties: Set<String> = []
        var stubTypes: Set<String> = []
        var throwingDeclarations: Set<String> = []
        var typealiases: [String: Set<Symbol>] = [:]
        var unresolvedCalls = 0
        var valueWitnesses: [String: Set<String>] = [:]
        var views: [String: String] = [:]
        var witnesses: [String: [String: Witness]] = [:]
        var wrappedValues: [String: String] = [:]
        var wrappers: [String: String] = [:]

        /// Members that a value type's conformances call implicitly.
        private static let valueWitnessNames: Set<String> = [
            "!=(_:_:)", "<(_:_:)", "<=(_:_:)", "==(_:_:)", ">(_:_:)", ">=(_:_:)", "debugDescription",
            "description", "hash(into:)", "hashValue", "~=(_:_:)",
        ]

        func ingest(_ file: IndexedFile) {
            modules[file.path] = file.module
            for occurrence in file.occurrences {
                let symbol = occurrence.symbol
                let declares = !occurrence.roles.intersection([.declaration, .definition]).isEmpty
                for relation in occurrence.relations {
                    if relation.roles.contains(.extendedBy) {
                        extensions[relation.symbol.usr] = symbol.usr
                    }
                    guard relation.roles.contains(.overrideOf) else { continue }
                    overriders[relation.symbol.usr, default: []].insert(symbol.usr)
                    // A conformance records every witness at the conforming type, including
                    // members declared in extensions and protocol extension defaults.
                    if !declares,
                       let type = occurrence.relations.first(where: { $0.roles.contains(.containedBy) })?.symbol
                    {
                        witnesses[type.usr, default: [:]][relation.symbol.usr] =
                            Witness(implementation: symbol, owner: type, requirement: relation.symbol)
                    }
                }
                guard declares else { continue }
                declaringOccurrence[symbol.usr] = occurrence
                if [5, 6, 7, 8].contains(symbol.kind) {
                    nominal[symbol.usr] = symbol
                }
                let owner = occurrence.relations.first { $0.roles.contains(.childOf) }?.symbol
                if let owner {
                    owners[symbol.usr] = owner.usr
                    if Self.valueWitnessNames.contains(symbol.name) {
                        valueWitnesses[owner.usr, default: []].insert(symbol.usr)
                    }
                    if symbol.name == "wrappedValue" {
                        wrappedValues[owner.usr] = symbol.usr
                    }
                }
                if let owner, owner.kind == 8 {
                    requirements[symbol.usr] = owner.usr
                }
                if symbol.kind == 15, let owner {
                    enumCases[owner.usr, default: []].insert(symbol)
                    enumCaseOwners[symbol.usr] = owner
                }
                for relation in occurrence.relations {
                    if relation.roles.contains(.accessorOf) {
                        accessors[symbol.usr] = relation.symbol.usr
                    }
                    if let owner, relation.roles.contains(.overrideOf) {
                        witnesses[owner.usr, default: [:]][relation.symbol.usr] =
                            Witness(implementation: symbol, owner: owner, requirement: relation.symbol)
                    }
                }
            }
        }

        /// Extension members are children of their extension; key them by the extended type.
        func resolveExtensions() {
            for (member, owner) in owners {
                if let type = extensions[owner] {
                    owners[member] = type
                }
            }
            for (owner, members) in valueWitnesses {
                guard let type = extensions[owner] else { continue }
                valueWitnesses[type, default: []].formUnion(members)
                valueWitnesses[owner] = nil
            }
            for (owner, table) in witnesses {
                guard let type = extensions[owner] else { continue }
                witnesses[type, default: [:]].merge(table) { first, _ in first }
                witnesses[owner] = nil
            }
            for (owner, value) in wrappedValues {
                if let type = extensions[owner] {
                    wrappedValues[type] = value
                }
            }
        }

        /// The nominal types a type name denotes after resolving type aliases.
        func canonical(_ symbol: Symbol, visited: Set<String> = []) -> Set<Symbol> {
            guard symbol.kind == 11, let targets = typealiases[symbol.usr], !visited.contains(symbol.usr) else {
                return [symbol]
            }
            return Set(targets.flatMap { canonical($0, visited: visited.union([symbol.usr])) })
        }
    }

    private struct TypeContext {
        let isMain: Bool
        let isModifier: Bool
        let isProviderRoot: Bool
        let isReducer: Bool
        let isView: Bool
        let node: SyntaxIdentifier
        let pipe: Bool
        let symbol: Symbol
    }

    final class SourceModel: SyntaxVisitor {
        private struct Binding {
            let nonOptionalWitness: Bool
            let provider: Provider?
            let reference: Symbol?
            let snapshot: Bool
            let types: Set<Symbol>
        }

        private let byOffset: [Int: [Int]]
        private var consumed: Set<Int> = []
        private let converter: SourceLocationConverter
        private let file: IndexedFile
        private var fileScopes: [Scope] = []
        private let graph: Graph
        private var localBindings: [String: [String: Binding]] = [:]
        private let offsets: [Int]
        private var providerProperties: [String: Provider] = [:]
        /// Providers in scope at a visited reference, reused for the implicit accessors at that position.
        private var providersAt: [Int: [Provider]] = [:]
        private var stack: [(SyntaxIdentifier, Scope)] = []
        private let top: Scope
        private let tree: SourceFileSyntax
        private var types: [TypeContext] = []
        private static let bootstrapUSR =
            "s:12Dependencies16DependencyValuesV14EffectSwiftTCAE09bootstrapD7Contextyy0dE4Core0dH0VF"
        private static let definition: Roles = [.declaration, .definition]
        private static let mainActorUSR = "s:ScM"
        private static let pipeRuntimeType = "s:15EffectSwiftPipe0C7RuntimeC"
        private static let providerRootTypes: Set<String> = ["App", "Scene", "SwiftUI.App", "SwiftUI.Scene"]
        private static let runEffectUSR =
            "s:22ComposableArchitecture6EffectV0C8SwiftTCAE03runC05catch9operationACyxGys5Error_p_AA4SendVyxGtYaYbcSg_yALYaYbKctFZ"
        /// Modules that construct pipe runtimes for views and tests.
        private static let runtimeModules: Set<String> = ["EffectSwift", "EffectSwiftPipe", "EffectSwiftTesting"]
        private static let stageNames: Set<String> = [
            "Carry",
            "Delay",
            "Effect",
            "Event",
            "Input",
            "Loop",
            "Map",
            "Output",
            "Pairwise",
            "Scan",
        ]
        /// Standard library higher-order functions whose closures return the values they collect.
        private static let valueClosureFunctions: Set<String> = [
            "s:STsE10compactMapySayqd__Gqd__Sg7ElementQzKXEKlF",
            "s:STsE6reduceyqd__qd___qd__qd___7ElementQztKXEtKlF",
            "s:STsE7flatMapySay7ElementQyd__Gqd__ABQzKXEKSTRd__lF",
            "s:SlsE3mapySayqd__Gqd__7ElementQzqd_0_YKXEqd_0_YKs5ErrorRd_0_r0_lF",
            "s:Sq3mapyqd_0_Sgqd_0_xqd__YKXEqd__YKs5ErrorRd__Ri_d_0_r0_lF",
            "s:Sq7flatMapyqd_0_SgABxqd__YKXEqd__YKs5ErrorRd__Ri_d_0_r0_lF",
        ]

        init(file: IndexedFile, graph: Graph, roots: SourceRoots, tree: SourceFileSyntax) {
            self.file = file
            self.graph = graph
            self.tree = tree
            let converter = SourceLocationConverter(fileName: file.path, tree: tree)
            self.converter = converter
            let offsets = file.occurrences.map { occurrence in
                converter.position(ofLine: occurrence.coordinate.line, column: occurrence.coordinate.column).utf8Offset
            }
            self.offsets = offsets
            byOffset = Dictionary(grouping: offsets.indices) { offsets[$0] }
            top = Scope(
                id: file.path,
                name: roots.relative(file.path),
                owner: nil,
                site: Site(coordinate: .init(column: 1, line: 1), file: file.path)
            )
            top.range = 0 ..< tree.endPosition.utf8Offset
            graph.scopes[top.id] = top
            super.init(viewMode: .sourceAccurate)
        }

        /// Walks the file, then attributes every remaining index reference to its innermost scope.
        func build(_ tree: SourceFileSyntax) {
            walk(tree)
            sweep()
        }

        private var current: Scope {
            stack.last?.1 ?? top
        }

        /// The nearest enclosing declaration's name, for findings raised inside closures.
        private var enclosingName: String {
            stack.reversed().first { $0.1.name != "closure" }?.1.name ?? top.name
        }

        private func location(_ node: some SyntaxProtocol) -> Coordinate {
            let position = converter.location(for: node.positionAfterSkippingLeadingTrivia)
            return Coordinate(column: position.column, line: position.line)
        }

        private func site(_ node: some SyntaxProtocol) -> Site {
            Site(coordinate: location(node), file: file.path)
        }

        private func indices(_ node: some SyntaxProtocol) -> [Int] {
            byOffset[node.positionAfterSkippingLeadingTrivia.utf8Offset] ?? []
        }

        private func at(_ node: some SyntaxProtocol) -> [Occurrence] {
            indices(node).map { file.occurrences[$0] }
        }

        private func consume(_ occurrence: Occurrence, at node: some SyntaxProtocol) {
            for index in indices(node) where file.occurrences[index] == occurrence {
                consumed.insert(index)
            }
        }

        private func declaration(_ token: TokenSyntax) -> Symbol? {
            at(token).first {
                $0.symbol.name.split(separator: "(").first == token.text[...]
                    && !$0.roles.intersection(Self.definition).isEmpty && !$0.roles.contains(.implicit)
            }?.symbol
        }

        private func typeRef(_ node: some SyntaxProtocol, name: String? = nil) -> Symbol? {
            let tokens = node.tokens(viewMode: .sourceAccurate)
            for token in tokens where name == nil || name == token.text {
                if let symbol = at(token).first(where: {
                    $0.roles.contains(.reference) && [5, 6, 7, 8, 11].contains($0.symbol.kind)
                        && $0.symbol.name == token.text
                })?.symbol {
                    return symbol
                }
            }
            return nil
        }

        private func typeRefs(_ node: some SyntaxProtocol) -> Set<Symbol> {
            var references = Set(node.tokens(viewMode: .sourceAccurate).compactMap { token in
                typeRef(token).flatMap { namesValueType(token, symbol: $0) ? $0 : nil }
            })
            // `Any` has no declaration to index, and it erases the value's semantics.
            if node.tokens(viewMode: .sourceAccurate).contains(where: { $0.tokenKind == .keyword(.Any) }) {
                references.insert(Symbol(kind: 7, name: "Any", properties: 0, usr: "Any"))
            }
            return references
        }

        /// A namespace and a generic protocol bound do not introduce an
        /// instance of that type. Members and conforming values are checked at
        /// their own references.
        private func namesValueType(_ token: TokenSyntax, symbol: Symbol) -> Bool {
            guard let parent = token.parent else { return true }
            if let member = parent.parent?.as(MemberTypeSyntax.self), member.baseType.id == parent.id {
                return false
            }
            if symbol.kind == 8,
               parent.parent?.as(GenericParameterSyntax.self)?.inheritedType?.id == parent.id
            {
                return false
            }
            if symbol.usr == Self.mainActorUSR, parent.parent?.is(AttributeSyntax.self) == true {
                return false
            }
            var qualifier = parent
            if let specialization = parent.parent?.as(GenericSpecializationExprSyntax.self),
               specialization.expression.id == parent.id
            {
                qualifier = Syntax(specialization)
            }
            if let member = qualifier.parent?.as(MemberAccessExprSyntax.self),
               member.base?.id == qualifier.id, member.declName.baseName.text != "self"
            {
                return false
            }
            return true
        }

        private func serviceArgument(_ attribute: AttributeSyntax) -> Symbol? {
            guard case let .argumentList(arguments)? = attribute.arguments,
                  let first = arguments.first else { return nil }
            return typeRef(first.expression)
        }

        private func enter(_ node: some SyntaxProtocol, name: String, range: Range<Int>? = nil,
                           symbol: Symbol? = nil) -> Scope
        {
            let anchor = site(node)
            let fallback = "\(file.path):\(anchor.coordinate.line):\(anchor.coordinate.column):\(name)"
            let scope = Scope(id: symbol?.usr ?? fallback, name: name, owner: types.last?.symbol, site: anchor)
            scope.semanticName = symbol?.usr ?? (stack.last.map { $0.1.semanticName + "." } ?? "") + name
            scope.range = range ?? node.position.utf8Offset ..< node.endPosition.utf8Offset
            graph.scopes[scope.id] = scope
            fileScopes.append(scope)
            stack.append((node.id, scope))
            return scope
        }

        private func leave(_ node: some SyntaxProtocol) {
            if stack.last?.0 == node.id {
                stack.removeLast()
            }
        }

        private func attr(_ attributes: AttributeListSyntax, _ name: String) -> AttributeSyntax? {
            attributes.compactMap { $0.as(AttributeSyntax.self) }
                .first { $0.attributeName.trimmedDescription.split(separator: ".").last.map(String.init) == name }
        }

        private func type(_ node: some SyntaxProtocol, attributes: AttributeListSyntax,
                          inheritance: InheritanceClauseSyntax?, name: TokenSyntax)
        {
            guard let symbol = declaration(name) else { return }
            let inherited = inheritance?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
            registerRepresentable(inherited, symbol: symbol)
            let isMain = attr(attributes, "main") != nil
            let isView = inherited.contains { ["SwiftUI.View", "View"].contains($0) }
            let pipe = attr(attributes, "Pipe") != nil
            let reducer = attr(attributes, "Reducer") != nil || inherited.contains("Reducer")
                || inherited.contains("ComposableArchitecture.Reducer")
            if reducer {
                graph.reducerTypes.insert(symbol.usr)
            }
            if let layer = attr(attributes, "Layer"), let service = serviceArgument(layer) {
                graph.layerService[symbol.usr] = service.usr
            }
            if inherited.contains(where: { $0.hasPrefix("TurnSnapshot") || $0.hasPrefix("EffectTurnSnapshot") }) {
                graph.snapshots.insert(symbol.usr)
            }
            if isView {
                graph.views[symbol.usr] = graph.views[symbol.usr] ?? ""
            }
            types.append(TypeContext(
                isMain: isMain,
                isModifier: inherited.contains { ["SwiftUI.ViewModifier", "ViewModifier"].contains($0) },
                isProviderRoot: inherited.contains(where: Self.providerRootTypes.contains)
                    || !isView && attr(attributes, "Suite") != nil,
                isReducer: reducer,
                isView: isView,
                node: node.id,
                pipe: pipe,
                symbol: symbol
            ))
            if let macro = attr(attributes, "Pipe") {
                for occurrence in at(macro)
                    where occurrence.roles.contains([.definition, .implicit]) && occurrence.symbol.kind == 19
                {
                    if occurrence.relations
                        .contains(where: { $0.roles.contains(.childOf) && $0.symbol.usr == symbol.usr })
                    {
                        graph.signals[occurrence.symbol.usr] = occurrence.symbol
                    }
                }
            }
        }

        private func leaveType(_ node: some SyntaxProtocol) {
            if types.last?.node == node.id {
                types.removeLast()
            }
        }

        private func recordGenericParameters(_ clause: GenericParameterClauseSyntax?) {
            for parameter in clause?.parameters ?? [] {
                if let symbol = declaration(parameter.name) {
                    graph.genericParameters.insert(symbol.usr)
                }
            }
        }

        /// The types a construction or mount spells in its generic argument clause:
        /// `Pipe<A>(...)`, `Pipe<A>.init(...)`, or `Pipe<A>.self`. Nil without a clause.
        private func typeArguments(_ expression: ExprSyntax) -> Set<Symbol>? {
            if let call = expression.as(FunctionCallExprSyntax.self) {
                return typeArguments(call.calledExpression)
            }
            if let member = expression.as(MemberAccessExprSyntax.self), let base = member.base,
               ["init", "self"].contains(member.declName.baseName.text)
            {
                return typeArguments(base)
            }
            return expression.as(GenericSpecializationExprSyntax.self).map { typeRefs($0.genericArgumentClause) }
        }

        override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
            type(node, attributes: node.attributes, inheritance: node.inheritanceClause, name: node.name)
            guard let service = declaration(node.name), let macro = attr(node.attributes, "Service") else {
                return .visitChildren
            }
            graph.serviceSymbols[service.usr] = service
            // The generated members share the @Service anchor. Join its metadata and
            // its overload-specific initializer labels to the protocol witness USRs.
            let generated = at(macro).filter { $0.roles.contains(.implicit) }
            if let layer = generated.first(where: { $0.symbol.name == service.name + "Layer" && $0.symbol.kind == 6 })?
                .symbol,
               generated
                   .contains(where: { $0.symbol.name == "requirements" && graph.owners[$0.symbol.usr] == layer.usr }),
               generated.contains(where: { $0.symbol.name == "service" && graph.owners[$0.symbol.usr] == layer.usr })
            {
                graph.layerService[layer.usr] = service.usr
                graph.stubTypes.insert(layer.usr)
                let witnesses = graph.witnesses[layer.usr]?.values ?? [:].values
                let requirements = Dictionary(witnesses.map { ($0.implementation.usr, $0.requirement.usr) },
                                              uniquingKeysWith: { first, _ in first })
                for occurrence in generated where occurrence.roles.contains(.read)
                    && occurrence.symbol.name.hasPrefix("_") && graph.owners[occurrence.symbol.usr] == layer.usr
                {
                    for relation in occurrence.relations where relation.roles.contains(.containedBy) {
                        let enclosing = graph.accessors[relation.symbol.usr] ?? relation.symbol.usr
                        if let requirement = requirements[enclosing] {
                            graph
                                .labels[layer.usr,
                                        default: [:]][requirement] = String(occurrence.symbol.name.dropFirst())
                        }
                    }
                }
            }
            return .visitChildren
        }

        override func visitPost(_ node: ProtocolDeclSyntax) {
            leaveType(node)
        }

        override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
            type(node, attributes: node.attributes, inheritance: node.inheritanceClause, name: node.name)
            recordGenericParameters(node.genericParameterClause)
            return .visitChildren
        }

        override func visitPost(_ node: EnumDeclSyntax) {
            leaveType(node)
        }

        override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
            type(node, attributes: node.attributes, inheritance: node.inheritanceClause, name: node.name)
            recordGenericParameters(node.genericParameterClause)
            return .visitChildren
        }

        override func visitPost(_ node: ActorDeclSyntax) {
            leaveType(node)
        }

        override func visit(_ node: EnumCaseDeclSyntax) -> SyntaxVisitorContinueKind {
            if let owner = types.last?.symbol.usr {
                for item in node.elements {
                    if let clause = item.parameterClause {
                        graph.fields[owner, default: []].formUnion(typeRefs(clause))
                    }
                }
            }
            return .visitChildren
        }

        override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
            type(node, attributes: node.attributes, inheritance: node.inheritanceClause, name: node.name)
            recordGenericParameters(node.genericParameterClause)
            return .visitChildren
        }

        override func visitPost(_ node: StructDeclSyntax) {
            leaveType(node)
        }

        override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
            type(node, attributes: node.attributes, inheritance: node.inheritanceClause, name: node.name)
            recordGenericParameters(node.genericParameterClause)
            return .visitChildren
        }

        override func visitPost(_ node: ClassDeclSyntax) {
            leaveType(node)
        }

        override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
            if let symbol = typeRef(node.extendedType) {
                let inherited = node.inheritanceClause?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
                registerRepresentable(inherited, symbol: symbol)
                types.append(TypeContext(
                    isMain: false,
                    isModifier: inherited.contains { ["SwiftUI.ViewModifier", "ViewModifier"].contains($0) },
                    isProviderRoot: inherited.contains(where: Self.providerRootTypes.contains),
                    isReducer: graph.reducerTypes.contains(symbol.usr),
                    isView: false,
                    node: node.id,
                    pipe: false,
                    symbol: symbol
                ))
            }
            return .visitChildren
        }

        override func visitPost(_ node: ExtensionDeclSyntax) {
            leaveType(node)
        }

        override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
            if let symbol = declaration(node.name) {
                graph.typealiases[symbol.usr] = typeRefs(node.initializer.value)
            }
            return .visitChildren
        }

        override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
            let symbol = declaration(node.name)
            recordGenericParameters(node.genericParameterClause)
            if let symbol, let type = node.signature.returnClause?.type {
                graph.resultTypes[symbol.usr] = typeRefs(type)
                if isFunctionValued(type) {
                    graph.functionValues.insert(symbol.usr)
                }
            }
            if let symbol, node.signature.effectSpecifiers?.throwsClause != nil {
                graph.throwingDeclarations.insert(symbol.usr)
            }
            if node.body == nil && node.signature.effectSpecifiers?.throwsClause?.type == nil {
                return .skipChildren
            }
            let scope = enter(node, name: node.name.text, symbol: symbol)
            scope.effect = attr(node.attributes, "Effect") != nil
            scope.isOpaque = node.body == nil
            scope
                .boundary = attr(node.attributes, "Test") != nil ||
                (types.last?.isMain == true && node.name.text == "main")
            scope.root = scope.boundary
            scope.isAsync = node.signature.effectSpecifiers?.asyncSpecifier != nil
            let returnName = node.signature.returnClause?.type.trimmedDescription
            if let returnName, isErasedViewType(returnName) {
                graph.erasedViews.insert(scope.id)
            }
            scope.returnsEffect = returnName.map { !["()", "Swift.Void", "Void"].contains($0) } ?? false
            for parameter in node.signature.parameterClause.parameters {
                bindParameter(parameter.secondName ?? parameter.firstName, in: scope, type: parameter.type)
            }
            if let context = types.last, stack.count == 1 {
                let labels = node.signature.parameterClause.parameters.map(\.firstName.text)
                // A modifier's body(content:) is its view body.
                if context.isModifier, node.name.text == "body", labels == ["content"] {
                    graph.views[context.symbol.usr] = scope.id
                }
                if context.isReducer, node.name.text == "reduce", labels == ["into", "action"] {
                    graph.reducers[context.symbol.usr] = graph.reducers[context.symbol.usr] ?? scope.id
                }
            }
            scope.permitsImplicitReturn = returnName.map { !["()", "Swift.Void", "Void"].contains($0) } ?? false
            if let clause = node.signature.effectSpecifiers?.throwsClause {
                scope.throwsClause = true
                if let type = clause.type {
                    scope.contract = type.trimmedDescription == "Never" ? [] : [ErrorAtom(type: errorType(type))]
                }
            }
            return .visitChildren
        }

        override func visitPost(_ node: FunctionDeclSyntax) {
            leave(node)
        }

        override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
            let symbol = declaration(node.initKeyword)
            recordGenericParameters(node.genericParameterClause)
            if let symbol, node.signature.effectSpecifiers?.throwsClause != nil {
                graph.throwingDeclarations.insert(symbol.usr)
            }
            guard node.body != nil else { return .skipChildren }
            let scope = enter(node, name: "init", symbol: symbol)
            for parameter in node.signature.parameterClause.parameters {
                bindParameter(parameter.secondName ?? parameter.firstName, in: scope, type: parameter.type)
            }
            if let clause = node.signature.effectSpecifiers?.throwsClause {
                scope.throwsClause = true
                if let type = clause.type {
                    scope.contract = [ErrorAtom(type: errorType(type))]
                }
            }
            return .visitChildren
        }

        override func visitPost(_ node: InitializerDeclSyntax) {
            leave(node)
        }

        override func visit(_ node: DeinitializerDeclSyntax) -> SyntaxVisitorContinueKind {
            let scope = enter(node, name: "deinit", symbol: declaration(node.deinitKeyword))
            if let owner = types.last?.symbol.usr {
                graph.deinits[owner] = scope.id
            }
            return .visitChildren
        }

        override func visitPost(_ node: DeinitializerDeclSyntax) {
            leave(node)
        }

        override func visit(_ node: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
            guard let block = node.accessorBlock else { return .skipChildren }
            let scope = enter(node, name: "subscript", symbol: declaration(node.subscriptKeyword))
            scope.permitsImplicitReturn = true
            markThrowingAccessors(block, scope: scope)
            return .visitChildren
        }

        override func visitPost(_ node: SubscriptDeclSyntax) {
            leave(node)
        }

        override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
            guard let binding = node.bindings.first else { return .visitChildren }
            guard let token = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier else {
                bindTupleProviders(binding)
                return .visitChildren
            }
            let symbol = declaration(token)
            let value = binding.initializer?.value
            let references = binding.typeAnnotation.map { typeRefs($0.type) } ?? value.map { inferredTypes($0) } ?? []
            let atType = isAtType(node)
            let isStatic = node.modifiers.contains { ["class", "static"].contains($0.name.text) }
            let shared = isStatic || (atType && types.isEmpty) || node.modifiers.trimmedDescription
                .contains("nonisolated(unsafe)")
            let nonOptionalWitness = binding.typeAnnotation.map { isFunctionType($0.type) }
                ?? (node.bindingSpecifier.text == "let" && (value.map(isNonOptionalWitness) ?? false))
            if let symbol {
                if nonOptionalWitness {
                    graph.nonOptionalWitnesses.insert(symbol.usr)
                }
                if binding.typeAnnotation.map({ isFunctionValued($0.type) }) ?? value.map(isFunctionValue) ?? false {
                    graph.functionValues.insert(symbol.usr)
                }
                if let spelling = binding.typeAnnotation?.type.trimmedDescription, isErasedViewType(spelling) {
                    graph.erasedViews.insert(symbol.usr)
                }
                graph.storage[symbol.usr] = ValueStorage(
                    mutable: node.bindingSpecifier.text == "var",
                    shared: shared,
                    types: references
                )
                if atType, !shared, isStored(binding), let owner = types.last?.symbol.usr {
                    graph.fields[owner, default: []].formUnion(references)
                    graph.storedProperties.insert(symbol.usr)
                    if let wrapper = wrapperType(node.attributes), wrapper.usr != Self.mainActorUSR {
                        graph.wrappers[symbol.usr] = wrapper.usr
                    }
                }
            }

            if atType, let pipe = attr(node.attributes, "PipeState"), let owner = types.last?.symbol {
                let argument: Set<Symbol> = serviceArgument(pipe).map { [$0] } ?? []
                var typeArguments: Set<Symbol>?
                if case let .argumentList(arguments)? = pipe.arguments, let first = arguments.first {
                    typeArguments = self.typeArguments(first.expression)
                }
                graph.pipeStates.append(PipeStateMount(name: owner.name, owner: owner.usr, site: site(pipe),
                                                       typeArguments: typeArguments, types: argument))
            }
            if let symbol, atType {
                let getterExpression = binding.accessorBlock.flatMap { block -> ExprSyntax? in
                    guard case let .getter(items) = block.accessors else { return nil }
                    return items.first?.item.as(ExprSyntax.self)
                }
                if let provider = (value ?? getterExpression).flatMap(provider) {
                    providerProperties[symbol.usr] = provider
                    graph.providerProperties[symbol.usr] = provider
                }
            }
            if let block = binding.accessorBlock, let symbol, !isStored(binding) {
                let scope = enter(
                    node,
                    name: token.text == "body" ? types.last?.symbol.name ?? token.text : token.text,
                    symbol: symbol
                )
                scope.permitsImplicitReturn = true
                markThrowingAccessors(block, scope: scope)
                if token.text == "body", let context = types.last {
                    if context.isView || context.isProviderRoot || graph.views[context.symbol.usr] != nil {
                        graph.views[context.symbol.usr] = scope.id
                    }
                    if context.isReducer {
                        graph.reducers[context.symbol.usr] = scope.id
                    }
                    scope.root = context.isMain
                    scope.pipe = context.pipe
                    if context.pipe {
                        graph.pipes[context.symbol.usr] = scope.id
                    }
                }
            } else if let value {
                if let use = unwrapUse(value) {
                    current.locals[token.text] = (use.symbol, use.site)
                } else {
                    current.locals.removeValue(forKey: token.text)
                }
                bind(token.text, in: current, nonOptionalWitness: nonOptionalWitness,
                     provider: provider(value), types: references)
                enterInitializer(node, isStatic: isStatic, symbol: symbol, value: value)
            }
            return .visitChildren
        }

        override func visitPost(_ node: VariableDeclSyntax) {
            leave(node)
        }

        /// A stored instance property's observers run on every write to it, so each is a
        /// scope those writes reach. Observers of locals stay in their enclosing scope.
        override func visit(_ node: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
            guard ["didSet", "willSet"].contains(node.accessorSpecifier.text),
                  let binding = node.parent?.parent?.parent?.as(PatternBindingSyntax.self), isStored(binding),
                  let variable = binding.parent?.parent?.as(VariableDeclSyntax.self), isAtType(variable),
                  !types.isEmpty, !variable.modifiers.contains(where: { ["class", "static"].contains($0.name.text) }),
                  let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier,
                  let property = declaration(name),
                  let accessor = at(node.accessorSpecifier).first(where: {
                      !$0.roles.intersection(Self.definition).isEmpty
                          && $0.relations.contains { $0.roles.contains(.accessorOf) }
                  })?.symbol
            else { return .visitChildren }
            let scope = enter(node, name: "\(property.name).\(node.accessorSpecifier.text)", symbol: accessor)
            graph.observers[property.usr, default: []].append(scope.id)
            return .visitChildren
        }

        override func visitPost(_ node: AccessorDeclSyntax) {
            leave(node)
        }

        /// Lazily evaluated globals and statics, stored defaults run by every
        /// initializer, and the locals a pipe body computes at mount are scopes
        /// reached from their reads or the type's initializers.
        private func enterInitializer(_ node: VariableDeclSyntax, isStatic: Bool, symbol: Symbol?, value: ExprSyntax) {
            guard let symbol else { return }
            let range = value.position.utf8Offset ..< value.endPosition.utf8Offset
            if isAtType(node), !isStatic, let owner = types.last?.symbol.usr {
                let scope = enter(node, name: "\(symbol.name) default", range: range, symbol: Symbol(
                    kind: symbol.kind, name: symbol.name, properties: symbol.properties, usr: symbol.usr + "#default"
                ))
                scope.storedInitializer = true
                graph.initializers[owner, default: []].append(scope.id)
            } else if isAtType(node) || isStatic {
                _ = enter(node, name: symbol.name, range: range, symbol: symbol)
            } else if current.pipe {
                let parent = current
                let scope = enter(node, name: "\(parent.name).let \(symbol.name)", range: range, symbol: symbol)
                parent.children.append(scope)
            }
        }

        override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
            let parent = current
            let call = parentCall(node)
            let preview = node.parent?.as(MacroExpansionExprSyntax.self)
            let declarationPreview = node.parent?.as(MacroExpansionDeclSyntax.self)
            let isPreview = preview?.macroName.text == "Preview" || declarationPreview?.macroName.text == "Preview"
            let noun = call.flatMap { recognizedStage($0) }
            let labelAtCall = node.parent?.as(LabeledExprSyntax.self)?.label?.text
            let stage = noun.map { name in labelAtCall.map { "\(name).\($0)" } ?? name }
            let key = call?.arguments.first?.expression.trimmedDescription ?? ""
            let label = [preview?.arguments.first?.expression.trimmedDescription,
                         declarationPreview?.arguments.first?.expression.trimmedDescription].compactMap { $0 }.first
            var name = stage.map { "\($0)(\($0 == "Effect" ? "on: " : "")\(key))" } ?? "closure"
            if isPreview {
                name = "#Preview" + (label.map { "(\($0))" } ?? "")
            }
            if noun != nil, let owner = types.last?.symbol {
                name = "\(owner.name).\(name)"
            }
            let callee = call.flatMap(callOccurrence)?.symbol
            let scope = enter(node, name: name)
            scope.stage = stage
            if let callee, isTask(callee) {
                scope.canThrowTask = true
                scope.detached = isDetachedTask(callee)
            }
            if let clause = node.signature?.parameterClause, case let .parameterClause(parameters) = clause {
                for parameter in parameters.parameters {
                    if let type = parameter.type {
                        bindParameter(parameter.secondName ?? parameter.firstName, in: scope, type: type)
                    }
                }
            }
            let unhandledBridgeOperation = call.map { bridgeOperation($0, callee: callee, closure: node) } ?? false
            scope.permitsImplicitReturn = noun.map { $0 != "Effect" || call?.arguments.contains {
                $0.label?.text == "sends"
            } == true } ?? callee.map { Self.valueClosureFunctions.contains($0.usr) } ?? false
            if let result = node.signature?.returnClause?.type.trimmedDescription {
                scope.permitsImplicitReturn = !["()", "Swift.Void", "Void"].contains(result)
            }
            scope.root = isPreview
            scope.boundary = isPreview || scope.canThrowTask || unhandledBridgeOperation
            scope.skipFromParent = isPreview
            if !scope.skipFromParent {
                parent.children.append(scope)
            }
            if let callee, noun == nil {
                parent.closureArguments.append(ClosureArgument(
                    callee: callee, site: site(node), spelling: call.flatMap { callToken($0.calledExpression) }?.text
                        ?? callee.name
                ))
            }
            return .visitChildren
        }

        /// Binds a parameter, and records one declared with a function type as a closure holder.
        private func bindParameter(_ name: TokenSyntax, in scope: Scope, type: TypeSyntax) {
            if isFunctionValued(type), let symbol = declaration(name) {
                graph.functionValues.insert(symbol.usr)
            }
            bind(name.text, in: scope, nonOptionalWitness: isFunctionType(type), types: typeRefs(type))
        }

        override func visitPost(_ node: ClosureExprSyntax) {
            leave(node)
        }

        override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
            let spelling = callToken(node.calledExpression)?.text ?? node.calledExpression.trimmedDescription
            guard let indexed = callOccurrence(node) else {
                // An associated-value pattern is parsed as a call, but the
                // compiler indexes its case as a reference without a call edge.
                if let token = callToken(node.calledExpression),
                   at(token).contains(where: { $0.symbol.kind == 15 && $0.roles.contains(.reference) })
                {
                    return .visitChildren
                }
                if node.calledExpression.is(ClosureExprSyntax.self) {
                    current.valueCalls.append(ValueCall(
                        flow: errorFlow(node), holder: nil, site: site(node.calledExpression), spelling: "closure"
                    ))
                    return .visitChildren
                }
                if let token = callToken(node.calledExpression), let holder = at(token).first(where: {
                    [13, 19, 20, 21, 25].contains($0.symbol.kind) && $0.roles.contains(.reference)
                })?.symbol {
                    current.valueCalls.append(ValueCall(
                        flow: errorFlow(node), holder: holder, site: site(node.calledExpression), spelling: spelling
                    ))
                    return .visitChildren
                }
                graph.unresolvedCalls += 1
                if current.stage != nil || !stack.isEmpty {
                    current.unresolved.append((site(node.calledExpression), spelling))
                }
                return .visitChildren
            }
            if let token = callToken(node.calledExpression) {
                consume(indexed, at: token)
            }
            graph.resolvedCalls += 1
            if indexed.relations.contains(where: { $0.roles.contains(.calledBy) || $0.roles.contains(.containedBy) }) {
                graph.relCalls += 1
            }
            let point = Site(coordinate: indexed.coordinate, file: file.path)
            let use = spelling == "use" ? ownUse(node) : nil
            let receiverUse = node.calledExpression.as(MemberAccessExprSyntax.self)?.base
                .flatMap { base in
                    unwrapUse(base) ?? base.as(DeclReferenceExprSyntax.self).flatMap { reference in
                        stack.reversed().lazy.compactMap { $0.1.locals[reference.baseName.text] }.first
                    }
                }

            let testPipe = spelling == "TestPipe" && indexed.symbol.usr.contains("EffectSwiftTesting")
            let livePipe = spelling == "mountPipe" && indexed.symbol.usr.hasPrefix("s:11EffectSwift9mountPipe")
            let view = testPipe || livePipe
                ? node.arguments.first.flatMap { argument in
                    if let constructor = argument.expression.as(FunctionCallExprSyntax.self),
                       callOccurrence(constructor)?.symbol.kind == 22
                    {
                        return typeRef(constructor.calledExpression)
                    }
                    let references = inferredTypes(argument.expression)
                    return references.count == 1 ? references.first : nil
                }
                : indexed.symbol.kind == 22
                ? (spelling == "Self" ? types.last?.symbol : typeRef(node.calledExpression, name: spelling)
                    ?? typeRef(node.calledExpression))
                : nil
            // A TestPipe runs with exactly the layers its builder returns.
            let providers = testPipe || livePipe ? closure(node).map(layerBindings) ?? [] : contextProviders(node)
            if let token = callToken(node.calledExpression) {
                providersAt[token.positionAfterSkippingLeadingTrivia.utf8Offset] = providers
            }

            let task = isTask(indexed.symbol)
            let misplacedProvide = isProvide(indexed.symbol) && types.last?.isProviderRoot != true
                && !stack.contains { $0.1.root && $0.1.owner?.usr == current.owner?.usr }
            if indexed.symbol.kind == 22, indexed.symbol.usr.hasPrefix(Self.pipeRuntimeType),
               !Self.runtimeModules.contains(file.module)
            {
                graph.containment[point] = (
                    "mount pipes with @PipeState or TestPipe; a direct PipeRuntime cannot prove its layers",
                    [enclosingName]
                )
            }
            if indexed.symbol.usr == Self.bootstrapUSR {
                checkBootstrap(node, at: point)
            }
            if indexed.symbol.usr == Self.runEffectUSR {
                let bridge = bridgeArguments(node)
                // A named operation's errors cannot be followed into the handler.
                if let operation = bridge.operation, !operation.is(ClosureExprSyntax.self), !bridge.handled {
                    graph.errorFindings[site(operation)] = (
                        "cannot prove the errors of \(operation.trimmedDescription) are handled", [enclosingName]
                    )
                }
            }
            let record = CallSite(
                awaited: isAwaited(node),
                discarded: discarded(node),
                flow: errorFlow(node),
                livePipe: livePipe,
                misplacedProvide: misplacedProvide,
                occurrence: indexed,
                providers: providers,
                service: receiverUse?.symbol,
                serviceOrigin: receiverUse?.site,
                site: point,
                spelling: spelling,
                testPipe: testPipe,
                throwingTask: task &&
                    (indexed.symbol.usr.contains("s5Error_p") || indexed.symbol.usr.contains("s5ErrorP_p")),
                typeArguments: indexed.symbol.kind == 22 ? typeArguments(node.calledExpression) : nil,
                use: use?.symbol,
                view: view
            )
            current.calls.append(record)
            // A callee can keep a closure held by a variable or a named function as
            // well as a literal one; the analysis keeps those that hold closures.
            for argument in node.arguments where !argument.expression.is(ClosureExprSyntax.self) {
                if let value = functionReference(argument.expression) {
                    current.closureArguments.append(ClosureArgument(
                        callee: indexed.symbol, site: site(argument.expression), spelling: spelling, value: value
                    ))
                } else if let result = resultCall(argument.expression), let value = callOccurrence(result)?.symbol {
                    current.closureArguments.append(ClosureArgument(
                        callee: indexed.symbol, site: site(argument.expression), spelling: spelling, value: value,
                        valueIsResult: true
                    ))
                }
            }
            if let stage = recognizedStage(node) {
                for argument in node.arguments {
                    let label = argument.label?.text
                    let seed = label == "initial" ||
                        (["Delay", "Pairwise"].contains(stage) && ["of", "seed"].contains(label ?? ""))
                    if seed, !argument.expression.is(ClosureExprSyntax.self) {
                        let key = node.arguments.first?.expression.trimmedDescription ?? ""
                        walkStage(argument.expression, named: "\(stage).\(label ?? "seed")(\(key))")
                    }
                    if ["Delay", "Input", "Map", "Output", "Scan"].contains(stage),
                       let value = argument.expression.as(MemberAccessExprSyntax.self),
                       value.declName.baseName.text == "self"
                    {
                        current.comparedTypes.formUnion(typeRefs(value))
                    }
                }
            }
            return .visitChildren
        }

        override func visit(_ node: IfExprSyntax) -> SyntaxVisitorContinueKind {
            if current.pipe {
                walkStage(node.conditions, named: "mount if")
            }
            return .visitChildren
        }

        override func visit(_ node: SwitchExprSyntax) -> SyntaxVisitorContinueKind {
            if current.pipe {
                walkStage(node.subject, named: "mount switch")
            }
            return .visitChildren
        }

        override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
            let name = node.baseName.text
            let occurrences = at(node.baseName)
            let location = occurrences.first
                .map { Site(coordinate: $0.coordinate, file: file.path) } ?? site(node.baseName)
            let providers = occurrences.isEmpty ? [] : contextProviders(node)
            providersAt[node.baseName.positionAfterSkippingLeadingTrivia.utf8Offset] = providers
            let functionName = name + "("
            // A writable key path can write through the property's setter wherever it is applied.
            let keyPathComponent = node.parent?.is(KeyPathPropertyComponentSyntax.self) == true
            for occurrence in occurrences
                where occurrence.roles.contains(.reference) &&
                (occurrence.symbol.name == name || occurrence.symbol.name.hasPrefix(functionName))
            {
                if occurrence.roles.contains(.read) || occurrence.roles.contains(.write) ||
                    [12, 16, 17, 18].contains(occurrence.symbol.kind) && !occurrence.roles.contains(.call)
                {
                    consume(occurrence, at: node.baseName)
                    let written = keyPathComponent && occurrence.symbol.kind == 19 ? Occurrence(
                        coordinate: occurrence.coordinate, relations: occurrence.relations,
                        roles: occurrence.roles.union(.write), symbol: occurrence.symbol
                    ) : occurrence
                    current.reads.append(ReadSite(
                        discarded: [12, 16, 17, 18].contains(occurrence.symbol.kind) && discarded(node),
                        occurrence: written, providers: providers, site: location, spelling: name
                    ))
                }
            }
            if let (scope, binding) = local(name) {
                if binding.snapshot && !isSnapshotMember(node, owner: scope) {
                    current.snapshotEscapes.append(location)
                }
                if let reference = binding.reference, scope.id != current.id || reference.kind == 7 {
                    let occurrence = Occurrence(
                        coordinate: location.coordinate,
                        relations: [],
                        roles: .read,
                        symbol: reference
                    )
                    current.referenceCaptures.append(ReadSite(occurrence: occurrence, site: location, spelling: name))
                }
            }
            return .visitChildren
        }

        override func visit(_ node: BinaryOperatorExprSyntax) -> SyntaxVisitorContinueKind {
            let token = node.operator
            for occurrence in at(token) where occurrence.roles.contains(.call) {
                consume(occurrence, at: token)
                current.calls.append(CallSite(
                    flow: errorFlow(node), occurrence: occurrence, site: site(token), spelling: token.text
                ))
            }
            return .visitChildren
        }

        override func visit(_ node: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
            for occurrence in at(node.leftSquare) where occurrence.roles.contains(.call) {
                consume(occurrence, at: node.leftSquare)
                current.calls.append(CallSite(
                    flow: errorFlow(node),
                    occurrence: occurrence,
                    site: site(node.leftSquare),
                    spelling: "subscript"
                ))
            }
            return .visitChildren
        }

        override func visit(_ node: AssignmentExprSyntax) -> SyntaxVisitorContinueKind {
            guard let elements = node.parent?.as(ExprListSyntax.self),
                  let target = elements.first, target.id != node.id else { return .visitChildren }
            if let member = target.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "rootView" {
                let replacement = elements.last?.as(FunctionCallExprSyntax.self).flatMap(callOccurrence)
                let known = replacement.map { graph.declaringOccurrence[$0.symbol.usr] != nil } == true
                if !known {
                    current.mountWrites.append(site(target))
                }
            }
            if let reference = target.as(DeclReferenceExprSyntax.self),
               let (_, binding) = local(reference.baseName.text), let provider = binding.provider
            {
                current.providerWrites.append((provider, site(target)))
            }
            return .visitChildren
        }

        override func visit(_ node: TryExprSyntax) -> SyntaxVisitorContinueKind {
            current.containsTry = true
            if node.questionOrExclamationMark?.text == "!" {
                let head = node.expression.as(FunctionCallExprSyntax.self).flatMap { callToken($0.calledExpression) }
                current.forcedTries.append((site(node), head?.text ?? node.expression.trimmedDescription))
            }
            return .visitChildren
        }

        override func visit(_ node: ForStmtSyntax) -> SyntaxVisitorContinueKind {
            if node.tryKeyword != nil {
                current.containsTry = true
                current.opaqueThrows.append((site(node), errorFlow(node).filter))
            }
            return .visitChildren
        }

        override func visit(_ node: ThrowStmtSyntax) -> SyntaxVisitorContinueKind {
            let atom = errorAtom(node.expression)
            current.throwsHere.append((atom, errorFlow(node).filter))
            return .visitChildren
        }

        /// Records every index reference the syntax visitors did not attribute: implicit
        /// operators, accessors, literal initializers, iterators, interpolation, and
        /// functions passed as values. Each lands in its innermost scope.
        private func sweep() {
            let ordered = fileScopes.sorted {
                ($0.range.lowerBound, -$0.range.upperBound) < ($1.range.lowerBound, -$1.range.upperBound)
            }
            for (index, occurrence) in file.occurrences.enumerated() where !consumed.contains(index) {
                guard occurrence.roles.contains(.reference),
                      occurrence.roles.intersection(Self.definition).isEmpty else { continue }
                let symbol = occurrence.symbol
                let offset = offsets[index]
                let scope = ordered.last { $0.range.contains(offset) } ?? top
                if [5, 6, 7, 8, 11].contains(symbol.kind) {
                    if let token = tree.token(at: AbsolutePosition(utf8Offset: offset)),
                       namesValueType(token, symbol: symbol)
                    {
                        scope.types.insert(symbol)
                    }
                    continue
                }
                guard symbol.kind != 1 else { continue }
                let point = Site(coordinate: occurrence.coordinate, file: file.path)
                let flow = tree.token(at: AbsolutePosition(utf8Offset: offset)).map { errorFlow($0, boundary: nil) }
                    ?? ErrorFlow()
                let providers = providersAt[offset] ?? []
                if occurrence.roles.contains(.call) || [12, 16, 17, 18, 22, 23, 24].contains(symbol.kind) {
                    scope.calls.append(CallSite(
                        flow: flow, implicit: true, occurrence: occurrence, providers: providers, site: point,
                        spelling: symbol.name
                    ))
                } else {
                    scope.reads.append(ReadSite(
                        occurrence: occurrence, providers: providers, site: point, spelling: symbol.name
                    ))
                }
            }
        }

        private func errorAtom(_ expression: ExprSyntax) -> ErrorAtom {
            let head = expression.as(FunctionCallExprSyntax.self)?.calledExpression ?? expression
            let enumCase = head.as(MemberAccessExprSyntax.self).flatMap { member in
                at(member.declName.baseName).first {
                    $0.roles.contains(.reference) && $0.symbol.kind == 15
                }?.symbol
            }
            let type = enumCase.flatMap { graph.enumCaseOwners[$0.usr] }
                ?? (expression.is(FunctionCallExprSyntax.self) ? typeRef(head) : nil)
                ?? (enumCase != nil ? typeRef(head) : nil)
            return ErrorAtom(enumCase: enumCase, type: type)
        }

        private func errorType(_ type: TypeSyntax) -> Symbol? {
            let symbol = typeRef(type)
            return symbol?.usr == "s:s5ErrorP" ? nil : symbol
        }

        private func errorFlow(_ node: some SyntaxProtocol) -> ErrorFlow {
            errorFlow(node, boundary: stack.last?.0)
        }

        private func errorFlow(_ node: some SyntaxProtocol, boundary: SyntaxIdentifier?) -> ErrorFlow {
            var filter = ErrorFilter()
            var forced = false
            var tried = false
            var child = Syntax(node)
            while let parent = child.parent, parent.id != boundary {
                if parent.is(ClosureExprSyntax.self) || parent.is(FunctionDeclSyntax.self)
                    || parent.is(InitializerDeclSyntax.self) || parent.is(AccessorBlockSyntax.self)
                {
                    break
                }
                if let attempt = parent.as(TryExprSyntax.self) {
                    tried = true
                    if attempt.questionOrExclamationMark?.text == "?" {
                        filter.all = true
                    } else if attempt.questionOrExclamationMark?.text == "!" {
                        forced = true
                    }
                }
                if let block = parent.as(DoStmtSyntax.self), child.id == block.body.id {
                    for clause in block.catchClauses {
                        if clause.catchItems.isEmpty {
                            filter.all = true
                        }
                        for item in clause.catchItems where item.whereClause == nil {
                            guard let pattern = item.pattern else { filter.all = true; continue }
                            if pattern.is(WildcardPatternSyntax.self) || pattern.is(IdentifierPatternSyntax.self) {
                                filter.all = true
                            } else if let match = pattern.as(IsTypePatternSyntax.self) {
                                if let type = typeRef(match.type) {
                                    if type.usr == "s:s5ErrorP" {
                                        filter.all = true
                                    } else {
                                        filter.types.insert(type.usr)
                                    }
                                }
                            } else {
                                let tokens = Array(pattern.tokens(viewMode: .sourceAccurate))
                                if let cast = tokens.firstIndex(where: { $0.text == "as" }),
                                   let token = tokens.dropFirst(cast + 1).first,
                                   let type = typeRef(token)
                                {
                                    if type.usr == "s:s5ErrorP" {
                                        filter.all = true
                                    } else {
                                        filter.types.insert(type.usr)
                                    }
                                } else if let token = tokens.last, let match = at(token).first(where: {
                                    $0.symbol.kind == 15 && $0.roles.contains(.reference)
                                }) {
                                    filter.cases.insert(match.symbol.usr)
                                }
                            }
                        }
                    }
                }
                child = parent
            }
            return ErrorFlow(filter: filter, forced: forced, tried: tried)
        }

        private func isAwaited(_ node: FunctionCallExprSyntax) -> Bool {
            var child = Syntax(node)
            while let parent = child.parent, parent.id != stack.last?.0 {
                if parent.is(AwaitExprSyntax.self)
                    || parent.as(VariableDeclSyntax.self)?.modifiers
                    .contains(where: { $0.name.text == "async" }) == true
                {
                    return true
                }
                if parent.is(CodeBlockItemSyntax.self) || parent.is(ClosureExprSyntax.self) {
                    break
                }
                child = parent
            }
            return false
        }

        private func discarded(_ node: some SyntaxProtocol) -> Bool {
            var expression = Syntax(node)
            while let parent = expression.parent {
                if parent.is(AwaitExprSyntax.self) || parent.is(TryExprSyntax.self) || parent
                    .is(ExpressionStmtSyntax.self)
                {
                    expression = parent
                    continue
                }
                if let item = parent.as(CodeBlockItemSyntax.self) {
                    if item.parent?.as(CodeBlockItemListSyntax.self)?.count == 1 {
                        return !current.permitsImplicitReturn && !current.canThrowTask
                    }
                    return true
                }
                if let initializer = parent.as(InitializerClauseSyntax.self) {
                    return initializer.parent?.as(PatternBindingSyntax.self)?.pattern
                        .is(WildcardPatternSyntax.self) == true
                }
                if let sequence = parent.parent?.as(SequenceExprSyntax.self), parent.is(ExprListSyntax.self) {
                    let elements = Array(sequence.elements)
                    let explicitDiscard = elements.count >= 3 && elements[0].is(DiscardAssignmentExprSyntax.self)
                        && elements[1].is(AssignmentExprSyntax.self) && elements[2].id == expression.id
                    guard explicitDiscard else { return false }
                    let conversions = elements.dropFirst(3)
                    return conversions
                        .isEmpty ||
                        (conversions.count == 2 && conversions.first?.is(UnresolvedAsExprSyntax.self) == true)
                }
                return false
            }
            return false
        }

        private func parentCall(_ closure: ClosureExprSyntax) -> FunctionCallExprSyntax? {
            var parent = closure.parent
            while let next = parent {
                if let call = next.as(FunctionCallExprSyntax.self) {
                    return call
                }
                if next.is(MacroExpansionExprSyntax.self) || next.is(MacroExpansionDeclSyntax.self) || next
                    .is(CodeBlockItemSyntax.self)
                {
                    break
                }
                parent = next.parent
            }
            return nil
        }

        private func closure(_ call: FunctionCallExprSyntax) -> ClosureExprSyntax? {
            call.trailingClosure ?? call.arguments.last?.expression.as(ClosureExprSyntax.self)
        }

        private func callToken(_ expression: ExprSyntax) -> TokenSyntax? {
            if let reference = expression.as(DeclReferenceExprSyntax.self) {
                return reference.baseName
            }
            if let member = expression.as(MemberAccessExprSyntax.self) {
                return member.declName.baseName
            }
            if let specialized = expression
                .as(GenericSpecializationExprSyntax.self)
            {
                return callToken(specialized.expression)
            }
            return nil
        }

        private func callOccurrence(_ call: FunctionCallExprSyntax) -> Occurrence? {
            guard let token = callToken(call.calledExpression) else { return nil }
            let occurrences = at(token)
                .filter { $0.roles.contains([.call, .reference]) && !$0.roles.contains(.implicit) }
            return occurrences.first { $0.symbol.name.split(separator: "(").first == token.text[...] }
                ?? occurrences.first { $0.symbol.kind == 22 }
        }

        private func recognizedStage(_ call: FunctionCallExprSyntax) -> String? {
            guard types.last?.pipe == true, let token = callToken(call.calledExpression),
                  Self.stageNames.contains(token.text),
                  callOccurrence(call)?.symbol.usr.contains("EffectSwiftPipe") == true else { return nil }
            return token.text
        }

        private func ownUse(_ call: FunctionCallExprSyntax) -> (symbol: Symbol, site: Site)? {
            guard let token = callToken(call.calledExpression), token.text == "use", call.arguments.count == 1,
                  let occurrence = callOccurrence(call),
                  occurrence.symbol.usr.hasPrefix("s:15EffectSwiftCore3use"),
                  let argument = call.arguments.first,
                  let service = typeRefs(argument.expression)
                      .first(where: { $0.kind == 8 }) ?? typeRef(argument.expression) else { return nil }
            return (service, site(token))
        }

        private func unwrapUse(_ expression: ExprSyntax) -> (symbol: Symbol, site: Site)? {
            var expression = expression
            while let unwrapped = expression.as(AwaitExprSyntax.self)?.expression ?? expression.as(TryExprSyntax.self)?
                .expression
            {
                expression = unwrapped
            }
            return expression.as(FunctionCallExprSyntax.self).flatMap(ownUse)
        }

        private func isAtType(_ node: VariableDeclSyntax) -> Bool {
            node.parent?.is(MemberBlockItemSyntax.self) == true || stack.isEmpty
        }

        private func isStored(_ binding: PatternBindingSyntax) -> Bool {
            switch binding.accessorBlock?.accessors {
            case .none:
                true
            case let .accessors(accessors):
                accessors.allSatisfy { ["didSet", "willSet"].contains($0.accessorSpecifier.text) }
            default:
                false
            }
        }

        private func markThrowingAccessors(_ block: AccessorBlockSyntax, scope: Scope) {
            guard case let .accessors(accessors) = block.accessors else { return }
            for accessor in accessors {
                guard let clause = accessor.effectSpecifiers?.throwsClause else { continue }
                scope.throwsClause = true
                if let type = clause.type {
                    scope.contract = [ErrorAtom(type: errorType(type))]
                }
            }
        }

        private func wrapperType(_ attributes: AttributeListSyntax) -> Symbol? {
            for attribute in attributes.compactMap({ $0.as(AttributeSyntax.self) }) {
                if let symbol = typeRef(attribute.attributeName) {
                    return symbol
                }
            }
            return nil
        }

        private func local(_ name: String) -> (Scope, Binding)? {
            for (_, scope) in stack.reversed() {
                if let binding = localBindings[scope.id]?[name] {
                    return (scope, binding)
                }
            }
            return nil
        }

        private func bind(_ name: String, in scope: Scope, nonOptionalWitness: Bool = false,
                          provider: Provider? = nil, types: Set<Symbol>)
        {
            let reference = types.first {
                $0.kind == 7 || graph.fields[$0.usr]?.contains(where: { $0.kind == 7 }) == true
            }
            let snapshot = types.contains {
                graph.snapshots.contains($0.usr)
                    || $0.kind == 6 && ["EffectSnapshot", "Snapshot"].contains($0.name)
                    || $0.kind == 8 && ["EffectTurnSnapshot", "TurnSnapshot"].contains($0.name)
            }
            guard nonOptionalWitness || reference != nil || provider != nil || snapshot || !types
                .isEmpty || local(name) != nil
            else { return }
            localBindings[scope.id, default: [:]][name] = Binding(
                nonOptionalWitness: nonOptionalWitness, provider: provider, reference: reference,
                snapshot: snapshot, types: types
            )
        }

        private func isSnapshotMember(_ node: DeclReferenceExprSyntax, owner: Scope) -> Bool {
            guard current.id == owner.id,
                  let member = node.parent?.as(MemberAccessExprSyntax.self) else { return false }
            return member.base?.id == node.id || member.declName.id == node.id
        }

        private func inferredTypes(_ expression: ExprSyntax) -> Set<Symbol> {
            if let call = expression.as(FunctionCallExprSyntax.self) {
                // Arguments can supply generic fields, so any type they name is kept.
                let arguments = typeRefs(call.arguments)
                if let symbol = callOccurrence(call)?.symbol, let results = graph.resultTypes[symbol.usr] {
                    return results.union(arguments)
                }
                return typeRefs(call.calledExpression).union(arguments)
            }
            if let reference = expression.as(DeclReferenceExprSyntax.self) {
                return local(reference.baseName.text)?.1.types ?? []
            }
            if let array = expression.as(ArrayExprSyntax.self) {
                return Set(array.elements.flatMap { inferredTypes($0.expression) })
            }
            if let tuple = expression.as(TupleExprSyntax.self) {
                return Set(tuple.elements.flatMap { inferredTypes($0.expression) })
            }
            return []
        }

        private func walkStage(_ node: some SyntaxProtocol, named name: String) {
            let parent = current
            let scope = enter(node, name: "\(types.last?.symbol.name ?? "Pipe").\(name)")
            scope.stage = name
            parent.children.append(scope)
            walk(node)
            leave(node)
        }

        private func isErasedViewType(_ spelling: String) -> Bool {
            [
                "AnyView", "SwiftUI.AnyView", "any View", "any SwiftUI.View", "UIViewController",
                "UIKit.UIViewController", "NSViewController", "AppKit.NSViewController",
            ].contains(spelling)
        }

        private func registerRepresentable(_ inherited: [String], symbol: Symbol) {
            if inherited.contains(where: {
                ["NSViewControllerRepresentable", "NSViewRepresentable", "UIViewControllerRepresentable",
                 "UIViewRepresentable"].contains($0.split(separator: ".").last.map(String.init) ?? $0)
            }) {
                graph.representables.insert(symbol.usr)
            }
        }

        private func isProvide(_ symbol: Symbol) -> Bool {
            symbol.name == "provide(_:)" && symbol.usr.hasPrefix("s:7SwiftUI4ViewP") && symbol.usr.contains("Effect")
        }

        /// The TCA bridge's operation and its error handler. Only an inline closure proves a handler.
        private func bridgeArguments(_ call: FunctionCallExprSyntax) -> (handled: Bool, operation: ExprSyntax?) {
            let operationTrails = call.additionalTrailingClosures.contains { $0.label.text == "operation" }
            let handler = call.arguments.first { $0.label?.text == "catch" }?.expression
                ?? (operationTrails ? call.trailingClosure.map(ExprSyntax.init) : nil)
            let operation = call.additionalTrailingClosures.first { $0.label.text == "operation" }
                .map { ExprSyntax($0.closure) }
                ?? call.arguments.first { $0.label?.text == "operation" }?.expression
                ?? (operationTrails ? nil : call.trailingClosure.map(ExprSyntax.init))
            return (handler?.is(ClosureExprSyntax.self) == true, operation)
        }

        /// The bridge's operation closure is an error boundary unless an inline handler catches its errors.
        private func bridgeOperation(_ call: FunctionCallExprSyntax, callee: Symbol?,
                                     closure: ClosureExprSyntax) -> Bool
        {
            guard callee?.usr == Self.runEffectUSR else { return false }
            let bridge = bridgeArguments(call)
            return bridge.operation?.id == closure.id && !bridge.handled
        }

        /// A Store's dependency closure is the only root that installs layers, and its
        /// last bootstrap replaces any earlier one.
        private func checkBootstrap(_ node: FunctionCallExprSyntax, at point: Site) {
            var child = Syntax(node)
            while let parent = child.parent {
                if let dependencies = parent.as(ClosureExprSyntax.self) {
                    let root = parentCall(dependencies).flatMap { call -> Bool? in
                        guard let token = callToken(call.calledExpression), ["Store", "TestStore"].contains(token.text),
                              callOccurrence(call)?.symbol.usr.contains("ComposableArchitecture") == true
                        else { return nil }
                        return call.additionalTrailingClosures
                            .contains { $0.label.text == "withDependencies" && $0.closure.id == dependencies.id }
                            || call.arguments.contains {
                                $0.label?.text == "withDependencies" && $0.expression.id == dependencies.id
                            }
                    } ?? false
                    guard root else { break }
                    let bootstraps = dependencies.statements.compactMap { statement in
                        statement.item.as(FunctionCallExprSyntax.self)
                            .flatMap { callOccurrence($0)?.symbol.usr == Self.bootstrapUSR ? $0 : nil }
                    }
                    if bootstraps.count > 1, bootstraps.last?.id != node.id {
                        graph.containment[point] = (
                            "a later bootstrapEffectContext replaces this context; bootstrap once", [enclosingName]
                        )
                    }
                    return
                }
                child = parent
            }
            graph.containment[point] = (
                "bootstrap the effect context only in a root Store or TestStore withDependencies closure",
                [enclosingName]
            )
        }

        /// The layers in scope at `origin`, outermost first: a later provider replaces an earlier one.
        private func contextProviders(_ origin: some SyntaxProtocol) -> [Provider] {
            var providers: [Provider] = []
            var child = Syntax(origin)
            while let parent = child.parent, !isProviderBoundary(parent) {
                if let member = parent.as(MemberAccessExprSyntax.self), member.base?.id == child.id,
                   let call = member.parent?.as(FunctionCallExprSyntax.self),
                   member.declName.baseName.text == "provide",
                   let symbol = callOccurrence(call)?.symbol, isProvide(symbol),
                   let layers = closure(call)
                {
                    providers = layerBindings(layers) + providers
                }
                if let childClosure = child.as(ClosureExprSyntax.self), let call = parentCall(childClosure),
                   let token = callToken(call.calledExpression)
                {
                    // Task-local layers do not cross into a detached task.
                    if callOccurrence(call).map({ isDetachedTask($0.symbol) }) == true {
                        break
                    }
                    let name = token.text
                    if ["Store", "TestStore"].contains(name),
                       callOccurrence(call)?.symbol.usr.contains("ComposableArchitecture") == true,
                       let dependencies = call.additionalTrailingClosures
                           .first(where: { $0.label.text == "withDependencies" })?.closure
                           ?? call.arguments.first(where: { $0.label?.text == "withDependencies" })?.expression
                           .as(ClosureExprSyntax.self),
                       dependencies.id != child.id
                    {
                        let bootstrap = dependencies.statements.compactMap { statement -> ExprSyntax? in
                            guard let call = statement.item.as(FunctionCallExprSyntax.self),
                                  callOccurrence(call)?.symbol.usr == Self.bootstrapUSR else { return nil }
                            return call.arguments.first?.expression
                        }.last
                        providers = (bootstrap.map(contextLayers) ?? []) + providers
                    }
                    if name == "withValue",
                       call.calledExpression.trimmedDescription == "EffectContext.$current.withValue",
                       let context = call.arguments.first?.expression
                    {
                        providers = contextLayers(context) + providers
                    }
                }
                child = parent
            }
            return providers
        }

        private func isProviderBoundary(_ node: Syntax) -> Bool {
            if node.is(FunctionDeclSyntax.self) || node.is(InitializerDeclSyntax.self)
                || node.is(DeinitializerDeclSyntax.self) || node.is(AccessorBlockSyntax.self)
            {
                return true
            }
            guard let variable = node.as(VariableDeclSyntax.self) else { return false }
            return variable.parent?.is(MemberBlockItemSyntax.self) == true
                || variable.parent?.parent?.parent?.is(SourceFileSyntax.self) == true
        }

        /// Layers supplied by `EffectContext().providing(A).providing(B)`, in application order.
        private func contextLayers(_ expression: ExprSyntax) -> [Provider] {
            guard let call = expression.as(FunctionCallExprSyntax.self),
                  let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base,
                  member.declName.baseName.text == "providing", let argument = call.arguments.first,
                  callOccurrence(call)?.symbol.usr.hasPrefix("s:15EffectSwiftCore") == true else { return [] }
            return contextLayers(base) + (provider(argument.expression).map { [$0] } ?? [])
        }

        private func isFunctionType(_ type: TypeSyntax) -> Bool {
            (type.as(AttributedTypeSyntax.self)?.baseType ?? type).is(FunctionTypeSyntax.self)
        }

        /// A function type, optional or not: a value that holds a closure.
        private func isFunctionValued(_ type: TypeSyntax) -> Bool {
            if let attributed = type.as(AttributedTypeSyntax.self) {
                return isFunctionValued(attributed.baseType)
            }
            if let optional = type.as(OptionalTypeSyntax.self) {
                return isFunctionValued(optional.wrappedType)
            }
            if let unwrapped = type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
                return isFunctionValued(unwrapped.wrappedType)
            }
            if let tuple = type.as(TupleTypeSyntax.self), tuple.elements.count == 1,
               let element = tuple.elements.first
            {
                return isFunctionValued(element.type)
            }
            return type.is(FunctionTypeSyntax.self)
        }

        /// A closure literal, a function, or a value already known to hold a closure.
        private func isFunctionValue(_ expression: ExprSyntax) -> Bool {
            if expression.is(ClosureExprSyntax.self) {
                return true
            }
            if let reference = expression.as(DeclReferenceExprSyntax.self),
               let (_, binding) = local(reference.baseName.text), binding.nonOptionalWitness
            {
                return true
            }
            return functionReference(expression).map {
                [12, 16, 17, 18].contains($0.kind) || graph.functionValues.contains($0.usr)
            } ?? false
        }

        /// The function, variable, parameter, or property an argument names without calling it.
        private func functionReference(_ expression: ExprSyntax) -> Symbol? {
            var expression = expression
            while let unwrapped = unwrapValue(expression) {
                expression = unwrapped
            }
            guard expression.is(DeclReferenceExprSyntax.self) || expression.is(MemberAccessExprSyntax.self),
                  let token = callToken(expression) else { return nil }
            return at(token).first { occurrence in
                occurrence.roles.contains(.reference) && !occurrence.roles.contains(.call)
                    && [12, 13, 16, 17, 18, 19, 20, 21, 25].contains(occurrence.symbol.kind)
            }?.symbol
        }

        /// The call an argument passes the result of, such as `makeJob()`.
        private func resultCall(_ expression: ExprSyntax) -> FunctionCallExprSyntax? {
            var expression = expression
            while let unwrapped = unwrapValue(expression) {
                expression = unwrapped
            }
            return expression.as(FunctionCallExprSyntax.self)
        }

        /// The value inside `x!`, `x?`, `try x`, `await x`, or `(x)`.
        private func unwrapValue(_ expression: ExprSyntax) -> ExprSyntax? {
            if let unwrapped = expression.as(ForceUnwrapExprSyntax.self) {
                return unwrapped.expression
            }
            if let chained = expression.as(OptionalChainingExprSyntax.self) {
                return chained.expression
            }
            if let attempt = expression.as(TryExprSyntax.self) {
                return attempt.expression
            }
            if let awaited = expression.as(AwaitExprSyntax.self) {
                return awaited.expression
            }
            if let tuple = expression.as(TupleExprSyntax.self), tuple.elements.count == 1,
               tuple.elements.first?.label == nil
            {
                return tuple.elements.first?.expression
            }
            return nil
        }

        private func witnessReference(_ expression: ExprSyntax) -> Symbol? {
            guard !expression.tokens(viewMode: .sourceAccurate).contains(where: { $0.text == "?" }),
                  let token = callToken(expression) else { return nil }
            return at(token).first { occurrence in
                occurrence.roles.contains(.reference) && !occurrence.roles.contains(.call)
                    && [12, 13, 16, 17, 18, 19, 20, 21].contains(occurrence.symbol.kind)
            }?.symbol
        }

        private func isNonOptionalWitness(_ expression: ExprSyntax) -> Bool {
            if expression.is(ClosureExprSyntax.self) {
                return true
            }
            if let reference = expression.as(DeclReferenceExprSyntax.self),
               let (_, binding) = local(reference.baseName.text)
            {
                return binding.nonOptionalWitness
            }
            guard let symbol = witnessReference(expression) else { return false }
            return [12, 16, 17, 18].contains(symbol.kind) || graph.nonOptionalWitnesses.contains(symbol.usr)
        }

        private func provider(_ expression: ExprSyntax) -> Provider? {
            if let call = expression.as(FunctionCallExprSyntax.self), let token = callToken(call.calledExpression) {
                if token.text == "recording", let owner = call.calledExpression.as(MemberAccessExprSyntax.self)?.base,
                   let type = typeRef(owner),
                   let usr = callOccurrence(call)?.symbol.usr,
                   usr.hasPrefix("s:15EffectSwiftCore15RecordableLayerP0aB7TestingE9recording4into")
                   || usr.hasPrefix(type.usr + "9recording")
                {
                    return Provider(labels: [], layer: type.usr, recording: true)
                }
                if let type = typeRef(call.calledExpression, name: token.text),
                   callOccurrence(call)?.symbol.kind == 22
                {
                    var labels: Set<String> = []
                    var references: [String: String] = [:]
                    for argument in call.arguments {
                        guard let label = argument.label?.text else { continue }
                        if isNonOptionalWitness(argument.expression) {
                            labels.insert(label)
                        } else if let symbol = witnessReference(argument.expression) {
                            references[label] = symbol.usr
                        }
                    }
                    return Provider(labels: labels, layer: type.usr, references: references)
                }
            }
            let token = callToken(expression)
            if let token, let (_, binding) = local(token.text), let provider = binding.provider {
                return provider
            }
            if let token,
               let symbol = at(token).first(where: { $0.roles.contains(.reference) && $0.symbol.kind == 19 })?.symbol
            {
                if let provider = providerProperties[symbol.usr] {
                    return provider
                }
                return Provider(labels: [], layer: symbol.usr)
            }
            return nil
        }

        private func bindTupleProviders(_ binding: PatternBindingSyntax) {
            guard let tuple = binding.pattern.as(TuplePatternSyntax.self),
                  let call = binding.initializer?.value.as(FunctionCallExprSyntax.self),
                  callOccurrence(call)?.symbol.usr.hasPrefix("s:12Dependencies") == true,
                  callToken(call.calledExpression)?.text == "withDependencies",
                  let operation = call.additionalTrailingClosures.first(where: { $0.label.text == "operation" })?
                      .closure,
                  operation.statements.count == 1,
                  let result = operation.statements.first?.item.as(TupleExprSyntax.self),
                  result.elements.count == tuple.elements.count else { return }
            for (element, value) in zip(tuple.elements, result.elements) {
                if let name = element.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                   let supplied = provider(value.expression)
                {
                    bind(name, in: current, provider: supplied, types: inferredTypes(value.expression))
                }
            }
        }

        /// A LayerBuilder's statements in source order; the last layer for a service wins.
        private func layerBindings(_ closure: ClosureExprSyntax) -> [Provider] {
            closure.statements.compactMap { $0.item.as(ExprSyntax.self).flatMap(provider) }
        }
    }

    func isDetachedTask(_ symbol: Symbol) -> Bool {
        isTask(symbol) && symbol.kind != 22
            && ["detached(", "immediateDetached("].contains(where: symbol.name.hasPrefix)
    }

    /// Task initializers and the detached and immediate factories, identified by the resolved declaration.
    func isTask(_ symbol: Symbol) -> Bool {
        symbol.usr.hasPrefix("s:ScT") && (symbol.kind == 22
            || ["detached(", "immediate(", "immediateDetached("].contains(where: symbol.name.hasPrefix))
    }
#endif
