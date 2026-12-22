#if os(macOS)
    extension Analyzer {
        func checkErrors(_ scopes: [Scope]) {
            for scope in scopes {
                for forced in scope.forcedTries {
                    emit("unhandled-error", "try! traps on errors from \(forced.spelling)", at: forced.site,
                         chain: [scope.name, forced.spelling])
                }
            }
            for (site, finding) in graph.errorFindings {
                emit("unhandled-error", finding.message, at: site, chain: finding.chain)
            }
            let throwing = scopes.filter {
                $0.throwsClause || $0.boundary || $0.containsTry || !$0.throwsHere.isEmpty || !$0.opaqueThrows.isEmpty
            }
            for scope in throwing {
                summaries[scope.id] = scope.contract ?? []
            }
            var changed = true
            while changed {
                changed = false
                for scope in throwing where scope.contract == nil {
                    var next = Set(scope.throwsHere.compactMap { atom, filter in filter.keeps(atom) ? atom : nil })
                    for call in scope.calls where propagates(call.flow) {
                        next.formUnion(errors(of: call).filter { escapes($0, through: call.flow.filter) })
                    }
                    // A closure value, an iterator, or a literal run in place has no summary.
                    for value in scope.valueCalls where propagates(value.flow) && value.flow.filter.keeps(.opaque) {
                        next.insert(.opaque)
                    }
                    for (_, filter) in scope.opaqueThrows where filter.keeps(.opaque) {
                        next.insert(.opaque)
                    }
                    if next != summaries[scope.id] {
                        summaries[scope.id] = next
                        changed = true
                    }
                }
            }
            for scope in throwing where scope.contract == nil {
                let raised = summaries[scope.id] ?? []
                guard scope.boundary && !raised.isEmpty || scope.effect && raised.contains(.opaque) else { continue }
                let union = Set(raised.map(\.name)).sorted().joined(separator: " | ")
                let origin = scope.calls.first { call in
                    propagates(call.flow) && errors(of: call).contains { escapes($0, through: call.flow.filter) }
                }?.spelling ?? scope.valueCalls.first { propagates($0.flow) }?.spelling
                emit("unhandled-error", "unhandled \(union) at \(scope.name)", at: scope.site,
                     chain: [scope.name] + (origin.map { [$0] } ?? []))
            }
        }

        /// The errors a call can raise, failing closed to `any Error` where no summary applies.
        func errors(of call: CallSite) -> Set<ErrorAtom> {
            let symbol = call.occurrence.symbol
            if let scope = target(symbol) {
                var raised = summaries[scope.id] ?? []
                if call.occurrence.roles.contains(.dynamic) {
                    for usr in overrides(of: symbol.usr) {
                        raised.formUnion(target(usr).map { summaries[$0.id] ?? [] }
                            ?? (graph.throwingDeclarations.contains(usr) ? [.opaque] : []))
                    }
                }
                return raised
            }
            // Local variable accessors never throw; closure values are recorded as value calls.
            if isLocal(symbol) {
                return []
            }
            let declared = graph.accessors[symbol.usr] ?? symbol.usr
            if graph.declaringOccurrence[declared] != nil || graph.declaringOccurrence[symbol.usr] != nil {
                return graph.throwingDeclarations.contains(symbol.usr) ? [.opaque] : []
            }
            return [.opaque]
        }

        private func propagates(_ flow: ErrorFlow) -> Bool {
            flow.tried && !flow.forced && !flow.filter.all
        }

        private func escapes(_ atom: ErrorAtom, through filter: ErrorFilter) -> Bool {
            guard filter.keeps(atom) else { return false }
            if atom.enumCase == nil, let type = atom.type,
               let cases = graph.enumCases[type.usr], !cases.isEmpty
            {
                return !cases.allSatisfy { filter.cases.contains($0.usr) }
            }
            return true
        }
    }
#endif
