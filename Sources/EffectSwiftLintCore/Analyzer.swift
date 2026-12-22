#if os(macOS)
    final class Analyzer {
        let configuration: RulesConfig
        let graph: Graph
        private(set) var diagnostics: Set<Diagnostic> = []
        var scopesRequiringContainment: Set<String> = []
        var serviceSummaries: [String: Set<String>] = [:]
        var summaries: [String: Set<ErrorAtom>] = [:]
        private lazy var generatedPrefixes = graph.pipes.keys.flatMap { pipe in
            ["11SampleFrameV", "14EffectSnapshotV", "6InputsV", "7SignalsV", "8SnapshotV"].map { pipe + $0 }
        }

        var purityUsesByScope: [String: [PurityUse]] = [:]
        private var targetCache: [String: [Scope]] = [:]

        init(configuration: RulesConfig, graph: Graph) {
            self.configuration = configuration
            self.graph = graph
        }

        func run() {
            resolveMounts()
            let scopes = graph.scopes.values.sorted { $0.id < $1.id }
            for (site, finding) in graph.containment {
                emit("unproved-containment", finding.message, at: site, chain: finding.chain)
            }
            checkStoredMounts(scopes)
            summarizeServices(scopes)
            for scope in scopes where scope.root {
                checkDI(scope)
            }
            // Imperative mounts have their own explicitly supplied context, even
            // when they are created outside a view, store, or test root.
            for scope in scopes {
                for call in scope.calls where call.livePipe || call.testPipe {
                    guard let type = call.view, let body = constructionBody(of: call, type: type) else {
                        emit("unproved-containment", "cannot resolve the concrete pipe mount",
                             at: call.site, chain: chain(scope, from: []))
                        continue
                    }
                    checkDI(body, chain: chain(scope, from: []), providing: call.providers)
                }
            }
            checkErrors(scopes)
            checkGenericArguments(scopes)
            for scope in scopes {
                if let stage = scope.stage, !stage.hasPrefix("Effect") {
                    checkPurity([scope])
                }
                if scope.pipe, !scope.comparedTypes.isEmpty {
                    checkPurity([], at: scope.site, chain: [scope.name], comparing: scope.comparedTypes)
                }
                if scope.effect || scope.stage?.hasPrefix("Effect") == true {
                    checkStructuredConcurrency(scope)
                }
                checkFloating(scope)
                checkRootProvision(scope)
            }
        }

        func emit(_ rule: String, _ message: String, at site: Site, chain: [String] = []) {
            diagnostics.insert(Diagnostic(rule, message, at: site, chain: chain))
        }

        /// Every scope a scope can run. Mounts are resolved before the passes, so this is stable.
        func targets(_ scope: Scope) -> [Scope] {
            if let cached = targetCache[scope.id] {
                return cached
            }
            let calls = scope.calls.flatMap { reached(by: $0.occurrence) }
            let constructed = scope.calls.compactMap { call -> Scope? in
                guard let type = call.view else { return nil }
                return constructionBody(of: call, type: type)
            }
            let reads = scope.reads.flatMap { reached(by: $0.occurrence) }
            let mounted = scope.owner.flatMap { owner in
                graph.views[owner.usr] == scope.id ? graph.mounts[owner.usr] : nil
            } ?? []
            let found = calls + constructed + reads + scope.children + mounted.sorted()
                .compactMap { graph.pipes[$0].flatMap { graph.scopes[$0] } }
            targetCache[scope.id] = found
            return found
        }

        /// The scopes a reference can run: its declaration, the overrides a dynamic
        /// call may dispatch to, the stored defaults and deinit that an initializer
        /// runs, the observers a write runs, and the wrapper behind a wrapped property.
        func reached(by occurrence: Occurrence) -> [Scope] {
            let symbol = occurrence.symbol
            var scopes = target(symbol).map { [$0] } ?? []
            if occurrence.roles.contains(.dynamic) {
                scopes += overrides(of: symbol.usr).sorted().compactMap { graph.scopes[$0] }
            }
            if symbol.kind == 22, let type = graph.owners[symbol.usr] {
                scopes += (graph.initializers[type] ?? []).compactMap { graph.scopes[$0] }
                scopes += graph.deinits[type].flatMap { graph.scopes[$0] }.map { [$0] } ?? []
            }
            let property = graph.accessors[symbol.usr] ?? symbol.usr
            if occurrence.roles.contains(.write) {
                scopes += (graph.observers[property] ?? []).compactMap { graph.scopes[$0] }
            }
            if let wrapper = graph.wrappers[property] {
                scopes += graph.wrappedValues[wrapper].flatMap { graph.scopes[$0] }.map { [$0] } ?? []
                scopes += (graph.initializers[wrapper] ?? []).compactMap { graph.scopes[$0] }
            }
            return scopes
        }

        func overrides(of usr: String) -> Set<String> {
            var found: Set<String> = []
            var pending = [usr]
            while let next = pending.popLast() {
                for child in graph.overriders[next] ?? [] where found.insert(child).inserted {
                    pending.append(child)
                }
            }
            return found
        }

        func constructionBody(of call: CallSite, type: Symbol) -> Scope? {
            for type in graph.canonical(type).sorted(by: { $0.usr < $1.usr }) {
                let id = call.testPipe || call.livePipe ? graph.pipes[type.usr]
                    : graph.views[type.usr].flatMap { $0.isEmpty ? nil : $0 } ?? graph.reducers[type.usr]
                if let scope = id.flatMap({ graph.scopes[$0] }) {
                    return scope
                }
            }
            return nil
        }

        func target(_ symbol: Symbol) -> Scope? {
            target(symbol.usr)
        }

        func target(_ usr: String) -> Scope? {
            graph.scopes[graph.accessors[usr] ?? usr]
        }

        func chain(_ scope: Scope, from path: [String]) -> [String] {
            scope.name == "closure" ? path : path + [scope.name]
        }

        func isLocal(_ symbol: Symbol) -> Bool {
            symbol.properties & (1 << 7) != 0
        }

        /// Members of the snapshots and address spaces @Pipe generates for an analyzed pipe.
        func isGeneratedPipeMember(_ symbol: Symbol) -> Bool {
            generatedPrefixes.contains { symbol.usr.hasPrefix($0) }
        }

        /// A @PipeState mount must name a concrete pipe the analysis can walk.
        private func resolveMounts() {
            for mount in graph.pipeStates {
                let pipes = mount.types.flatMap { graph.canonical($0) }.filter { graph.pipes[$0.usr] != nil }
                if pipes.isEmpty {
                    emit("unproved-containment", "cannot resolve the concrete pipe this @PipeState mounts",
                         at: mount.site, chain: [mount.name])
                }
                for pipe in pipes {
                    graph.mounts[mount.owner, default: []].insert(pipe.usr)
                }
            }
        }

        /// A stored property's default runs wherever its type is built, which no root dominates.
        private func checkStoredMounts(_ scopes: [Scope]) {
            for scope in scopes where scope.storedInitializer {
                for call in scope.calls {
                    let mounts = call.testPipe || call.livePipe || call.view.map { type in
                        graph.canonical(type).contains { graph.views[$0.usr] != nil || graph.pipes[$0.usr] != nil }
                    } == true
                    if mounts {
                        emit(
                            "unproved-containment",
                            "a stored property cannot mount \(call.spelling); build it in a body or test",
                            at: call.site,
                            chain: [scope.owner?.name ?? "", scope.name]
                        )
                    }
                }
            }
        }
    }
#endif
