#if os(macOS)
    private struct DIState: Hashable {
        let providers: [String: Provider]
        let scope: String
    }

    extension Analyzer {
        private static let time = Symbol(kind: 8, name: "Time", properties: 0, usr: "s:15EffectSwiftCore4TimeP")
        private static let timeLayer = "s:15EffectSwiftCore9TimeLayerV"
        private static let timeNow = Symbol(
            kind: 19, name: "now", properties: 0,
            usr: "s:15EffectSwiftCore4TimeP3now12_Concurrency15ContinuousClockV7InstantVvp"
        )

        func summarizeServices(_ scopes: [Scope]) {
            // Imports can make Time and service references visible without bringing
            // their declarations into this source-root selection.
            for scope in scopes {
                let direct = scope.calls.compactMap { call in
                    call.use?.name ?? call.service?.name ?? requiredService(call.occurrence.symbol)?.name
                } + scope.reads.compactMap { requiredService($0)?.name }
                if !direct.isEmpty {
                    serviceSummaries[scope.id] = Set(direct)
                }
            }
            var callers: [String: Set<String>] = [:]
            for scope in scopes {
                for callee in targets(scope) {
                    callers[callee.id, default: []].insert(scope.id)
                }
                if serviceSummaries[scope.id] != nil || !scope.mountWrites.isEmpty || !scope.providerWrites.isEmpty ||
                    scope.calls.contains(where: { isErasedView($0) || cannotResolveConstruction($0) }) ||
                    scope.reads.contains(where: { graph.erasedViews.contains($0.occurrence.symbol.usr) })
                {
                    scopesRequiringContainment.insert(scope.id)
                }
            }

            // A branch without a path to any DI check cannot emit a finding for
            // any provider context. Witness bodies are entered through a service
            // requirement, then use the same reachability check as other bodies.
            var pending = scopesRequiringContainment.sorted()
            var cursor = 0
            while cursor < pending.count {
                let callee = pending[cursor]
                cursor += 1
                let required = serviceSummaries[callee] ?? []
                for caller in callers[callee, default: []] {
                    let reachesCheck = scopesRequiringContainment.insert(caller).inserted
                    let before = serviceSummaries[caller]?.count ?? 0
                    if !required.isEmpty {
                        serviceSummaries[caller, default: []].formUnion(required)
                    }
                    if reachesCheck || serviceSummaries[caller]?.count ?? 0 != before {
                        pending.append(caller)
                    }
                }
            }
        }

        func checkRootProvision(_ scope: Scope) {
            for call in scope.calls where call.misplacedProvide {
                emit("unproved-containment", "provide service layers from an App, Scene, preview, or test root",
                     at: call.site, chain: chain(scope, from: []))
            }
        }

        func checkDI(_ root: Scope, chain: [String] = [], providing providers: [Provider] = []) {
            var visited: Set<DIState> = []
            var missing: Set<Site> = []

            func walk(_ scope: Scope, _ layers: [String: Provider], _ chain: [String]) {
                guard scopesRequiringContainment.contains(scope.id),
                      visited.insert(DIState(providers: layers, scope: scope.id)).inserted
                else { return }
                let path = self.chain(scope, from: chain)
                let providerWrites = scope.providerWrites.compactMap { provider, site in
                    merge([provider], into: [:]).isEmpty ? nil : site
                }
                for site in scope.mountWrites + providerWrites {
                    emit("unproved-containment", "cannot prove containment across a root view or provider reassignment",
                         at: site, chain: path)
                }
                func require(_ service: Symbol, _ layers: [String: Provider], at site: Site, witness: Symbol? = nil) {
                    let suffix = "use(\(service.name).self)" + (witness.map { ".\($0.name)" } ?? "")
                    guard let layer = layers[service.usr] else {
                        if missing.insert(site).inserted {
                            emit("missing-layer", "missing \(service.name) layer", at: site, chain: path + [suffix])
                        }
                        return
                    }
                    guard let witness else { return }
                    let requirement = graph.accessors[witness.usr] ?? witness.usr
                    let implementation = graph.witnesses[layer.layer]?[requirement]?.implementation
                    if graph.stubTypes.contains(layer.layer) || layer.layer == Self.timeLayer {
                        let label = graph.labels[layer.layer]?[requirement]
                            ?? (layer.layer == Self.timeLayer && requirement == Self.timeNow.usr ? "now" : nil)
                        guard let label else {
                            emit(
                                "unresolved-witness",
                                "cannot resolve generated requirement for \(service.name).\(witness.name)",
                                at: site,
                                chain: path + [suffix]
                            )
                            return
                        }
                        let reference = layer.references[label]
                        if !layer.recording, !layer.labels.contains(label),
                           reference.map({ graph.nonOptionalWitnesses.contains($0) }) != true
                        {
                            emit(
                                "missing-method",
                                "provider for \(service.name) has no provable implementation for \(label)",
                                at: site,
                                chain: path + [suffix]
                            )
                        }
                    } else if let implementation {
                        if let next = target(implementation) {
                            walk(next, layers, path + [suffix])
                        }
                    } else if !isBuiltInTime(layer.layer) {
                        emit("unresolved-witness", "cannot resolve provider for \(service.name).\(witness.name)",
                             at: site, chain: path + [suffix])
                    }
                }

                for call in scope.calls {
                    let nested = merge(call.providers, into: layers)
                    let symbol = call.occurrence.symbol
                    if isErasedView(call) {
                        emit("unproved-containment", "cannot prove EffectSwift containment through \(call.spelling)",
                             at: call.site, chain: path + [call.spelling])
                    }
                    if let type = call.view {
                        // A TestPipe runs with exactly the layers its builder returns.
                        if let body = constructionBody(of: call, type: type) {
                            walk(body, call.testPipe || call.livePipe ? merge(call.providers, into: [:]) : nested, path)
                        } else if isKnownConstructionType(type) {
                            emit("unproved-containment", "cannot resolve concrete body for \(type.name)",
                                 at: call.site, chain: path)
                        }
                    }
                    if let service = call.use {
                        require(service, nested, at: call.site)
                    }
                    if let service = call.service ?? requiredService(symbol) {
                        require(service, nested, at: call.serviceOrigin ?? call.site, witness: symbol)
                    }
                    for next in reached(by: call.occurrence) {
                        walk(next, nested, path)
                    }
                }
                for read in scope.reads {
                    let nested = merge(read.providers, into: layers)
                    if graph.erasedViews.contains(read.occurrence.symbol.usr) {
                        emit(
                            "unproved-containment",
                            "cannot resolve type-erased view \(read.spelling)",
                            at: read.site,
                            chain: path
                        )
                    }
                    for next in reached(by: read.occurrence) {
                        walk(next, nested, path)
                    }
                    if let service = requiredService(read) {
                        let symbol = read.occurrence.symbol
                        require(
                            service,
                            nested,
                            at: read.site,
                            witness: service.usr == Self.time.usr ? Self.timeNow : symbol
                        )
                    }
                }
                // Task.detached does not inherit task-local layers.
                for next in scope.children {
                    walk(next, next.detached ? [:] : layers, path)
                }
                if let owner = scope.owner, graph.views[owner.usr] == scope.id {
                    for pipe in (graph.mounts[owner.usr] ?? []).sorted() {
                        if let body = graph.pipes[pipe].flatMap({ graph.scopes[$0] }) {
                            walk(body, layers, path)
                        }
                    }
                }
            }

            walk(root, merge(providers, into: [:]), chain)
        }

        /// Applies providers in order, so a later layer for a service replaces an earlier one.
        private func merge(_ providers: [Provider], into inherited: [String: Provider]) -> [String: Provider] {
            var layers = inherited
            for supplied in providers {
                let provider = graph.providerProperties[supplied.layer] ?? supplied
                if let service = graph.layerService[provider.layer] {
                    layers[service] = provider
                } else if let owner = graph.witnesses[provider.layer],
                          let service = owner.keys.compactMap({ graph.requirements[$0] })
                              .first(where: { $0 == Self.time.usr })
                {
                    layers[service] = provider
                } else if provider.layer == Self.timeLayer || isBuiltInTime(provider.layer) {
                    layers[Self.time.usr] = provider
                }
            }
            return layers
        }

        private func isBuiltInTime(_ layer: String) -> Bool {
            ["s:18EffectSwiftTesting9TestClockC", "s:15EffectSwiftCore8LiveTimeV"].contains(layer)
        }

        private func service(for witness: Symbol) -> Symbol? {
            let usr = graph.accessors[witness.usr] ?? witness.usr
            return graph.requirements[usr].flatMap { graph.serviceSymbols[$0] }
        }

        private func requiredService(_ read: ReadSite) -> Symbol? {
            let usr = read.occurrence.symbol.usr
            if read.spelling == "now",
               usr.contains("Snapshot") || usr.contains("EffectSwiftPipe") && usr.contains("PipeTurn")
            {
                return Self.time
            }
            return requiredService(read.occurrence.symbol)
        }

        /// A service witness the caller needs provided. Time is required only through
        /// `turn.now`; the runtime's own clock reads fall back to live time.
        private func requiredService(_ symbol: Symbol) -> Symbol? {
            let service = service(for: symbol)
            return service?.usr == Self.time.usr ? nil : service
        }

        private func cannotResolveConstruction(_ call: CallSite) -> Bool {
            guard let type = call.view else { return false }
            return isKnownConstructionType(type) && constructionBody(of: call, type: type) == nil
        }

        private func isKnownConstructionType(_ type: Symbol) -> Bool {
            graph.canonical(type).contains { graph.views[$0.usr] != nil || graph.reducerTypes.contains($0.usr) }
        }

        private func isErasedView(_ call: CallSite) -> Bool {
            // Accessors carry no construction; erased stored views are checked at their reads.
            guard !call.implicit, !isLocal(call.occurrence.symbol) else { return false }
            let usr = call.occurrence.symbol.usr
            if graph.erasedViews.contains(usr) || call.view.map({ graph.representables.contains($0.usr) }) == true {
                return true
            }
            if target(call.occurrence.symbol) == nil {
                // Swift IndexStore supplies the imported signature in the USR even
                // when its source and return-type syntax are outside the selection.
                if usr.contains("7AnyViewV") || usr.contains("4View_p")
                    || usr.contains("So16UIViewControllerC") || usr.contains("So16NSViewControllerC")
                {
                    return true
                }
                if !usr.hasPrefix("s:7SwiftUI"), !usr.hasPrefix("s:11SwiftUICore"), !usr.hasPrefix("s:Sc"),
                   call.occurrence.symbol.kind != 22, usr.contains("Qr")
                {
                    return true
                }
            }
            if ["AnyView", "NSHostingController", "UIHostingController"]
                .contains(call.spelling)
            {
                return usr.contains("SwiftUI") || usr.hasPrefix("c:objc") || usr.contains("UIKit") || usr
                    .contains("AppKit")
            }
            return usr.contains("UIKit") && (call.spelling == "present" || call.spelling == "setViewControllers")
        }
    }
#endif
