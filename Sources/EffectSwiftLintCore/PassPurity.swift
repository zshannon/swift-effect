#if os(macOS)
    extension Analyzer {
        /// Scope-local index facts. The caller's path and stage boundary are
        /// applied at each visit so shared helpers still report every route.
        enum PurityUse {
            case reference(Symbol, Site)
            case report(rule: String, message: String, site: Site)
            case signal(ReadSite, Set<Symbol>, trusted: Bool)
            case value(Symbol, Site)
        }

        /// Walks pure scopes and the value witnesses (==, <, hashing, descriptions) of every
        /// analyzed type whose values they handle. Generic standard library entry points
        /// such as `!=`, `max`, or Optional `==` dispatch to those witnesses.
        func checkPurity(_ stages: [Scope], at origin: Site? = nil, chain: [String] = [],
                         comparing compared: Set<Symbol> = [])
        {
            let stageIDs = Set(stages.map(\.id))
            var visited: Set<String> = []
            var played: Set<String> = []
            var pending = stages.map { ($0, chain) }

            func play(_ symbol: Symbol, _ path: [String], at site: Site) {
                for type in graph.canonical(symbol) where played.insert(type.usr).inserted {
                    // This walk already visits each field and its witnesses below.
                    checkValue(type, at: site, chain: path, descends: false, visited: [])
                    for usr in (graph.valueWitnesses[type.usr] ?? []).sorted() {
                        if let witness = target(usr) {
                            pending.append((witness, path + ["\(type.name) witness"]))
                        }
                    }
                    for field in graph.fields[type.usr] ?? [] {
                        play(field, path, at: site)
                    }
                }
            }

            if let origin {
                for type in compared.sorted(by: { $0.usr < $1.usr }) {
                    play(type, chain, at: origin)
                }
            }
            var nextScope = 0
            while nextScope < pending.count {
                let (scope, chain) = pending[nextScope]
                nextScope += 1
                guard visited.insert(scope.id).inserted else { continue }
                let path = self.chain(scope, from: chain)
                for use in purityUses(in: scope) {
                    switch use {
                    case let .reference(symbol, site):
                        checkValue(symbol, at: site, chain: path, visited: [])
                    case let .report(rule, message, site):
                        emit(rule, message, at: site, chain: path)
                    case let .signal(read, types, trusted):
                        if !stageIDs.contains(scope.id) {
                            emit("hidden-pipe-read", "pass \(read.spelling) into the helper from the stage closure",
                                 at: read.site, chain: path)
                        } else if trusted {
                            for type in types {
                                play(type, path, at: read.site)
                            }
                        } else {
                            emit("pure-opaque", "cannot prove purity of \(read.spelling)", at: read.site, chain: path)
                        }
                    case let .value(type, site):
                        play(type, path, at: site)
                    }
                }
                for next in targets(scope) {
                    pending.append((next, path))
                }
            }
        }

        /// A generic pipe's stages and comparisons run the witnesses of the types it is
        /// built with. Each site that builds one must spell its generic arguments so
        /// those types can be checked; an argument that is itself a generic parameter
        /// carries the obligation to the sites that build its declaration.
        func checkGenericArguments(_ scopes: [Scope]) {
            let generic = Set(graph.genericParameters.compactMap { graph.owners[$0] })
            var sites: [String: [(arguments: Set<Symbol>?, holder: String, site: Site)]] = [:]
            func record(_ type: Symbol, at site: Site, holder: String, spelled: Set<Symbol>?, within owner: Symbol?) {
                // An alias spells the arguments of the declaration it names.
                let alias = type.kind == 11 && graph.typealiases[type.usr] != nil
                for built in graph.canonical(type) where generic.contains(built.usr) {
                    let arguments = alias ? (spelled ?? []).union(graph.canonical(type).subtracting([built])) : spelled
                    // `Self(...)` and an unspecialized name inside the declaration bind its own parameters.
                    if arguments == nil, owner.map({ graph.canonical($0).contains(built) }) == true {
                        continue
                    }
                    sites[built.usr, default: []].append((arguments, holder, site))
                }
            }
            for scope in scopes {
                for call in scope.calls {
                    let symbol = call.occurrence.symbol
                    // A mount runs the pipe its argument builds; that construction is its own site.
                    if call.testPipe || call.livePipe {
                        continue
                    }
                    if symbol.kind == 22, let type = call.view {
                        record(type, at: call.site, holder: scope.name, spelled: call.typeArguments,
                               within: scope.owner)
                    }
                    if generic.contains(symbol.usr) {
                        // A generic function's or initializer's own arguments are inferred, never spelled.
                        sites[symbol.usr, default: []].append((nil, scope.name, call.site))
                    }
                }
            }
            for mount in graph.pipeStates {
                for type in mount.types {
                    record(type, at: mount.site, holder: mount.name, spelled: mount.typeArguments, within: nil)
                }
            }
            for pipe in graph.pipes.keys.sorted() where generic.contains(pipe) {
                let name = graph.nominal[pipe]?.name ?? pipe
                var concrete: [Site: (holder: String, types: Set<Symbol>)] = [:]
                var pending = [pipe]
                var visited: Set<String> = [pipe]
                let generics = "\(name) generic arguments"
                while let declaration = pending.popLast() {
                    let built = graph.nominal[declaration]?.name ?? graph.scopes[declaration]?.name ?? name
                    for (arguments, holder, site) in sites[declaration] ?? [] {
                        guard let arguments else {
                            emit("pure-opaque", "cannot prove the witnesses \(name) runs: spell the generic arguments "
                                + "of \(built) where it is built", at: site, chain: [holder, generics])
                            continue
                        }
                        for argument in arguments.flatMap({ graph.canonical($0) }) {
                            guard graph.genericParameters.contains(argument.usr) else {
                                concrete[site, default: (holder, [])].types.insert(argument)
                                continue
                            }
                            guard let owner = graph.owners[argument.usr] else {
                                emit("pure-opaque", "cannot follow \(argument.name) to the sites that bind it",
                                     at: site, chain: [holder, generics])
                                continue
                            }
                            if visited.insert(owner).inserted {
                                pending.append(owner)
                            }
                        }
                    }
                }
                let ordered = concrete.sorted { ($0.key.file, $0.key.coordinate) < ($1.key.file, $1.key.coordinate) }
                for (site, uses) in ordered {
                    checkPurity([], at: site, chain: [uses.holder, generics], comparing: uses.types)
                }
            }
        }

        private func purityUses(in scope: Scope) -> [PurityUse] {
            if let uses = purityUsesByScope[scope.id] {
                return uses
            }
            var uses: [PurityUse] = []

            func finding(_ rule: String, _ message: String, at site: Site) {
                uses.append(.report(rule: rule, message: message, site: site))
            }

            for type in scope.types.sorted(by: { $0.usr < $1.usr }) {
                uses.append(.value(type, scope.site))
            }
            for read in scope.reads {
                let symbol = read.occurrence.symbol
                let storage = graph.storage[symbol.usr]
                if isLocal(symbol) {
                    for type in storage?.types ?? [] {
                        uses.append(.value(type, read.site))
                    }
                } else if ambient(symbol) {
                    finding("pure-ambient", "ambient read \(read.spelling) in a pure stage", at: read.site)
                } else if read.occurrence.roles.contains(.write),
                          storage?.shared == true || [20, 21].contains(symbol.kind) || symbol.kind == 13
                {
                    finding("pure-write", "write to shared storage \(read.spelling)", at: read.site)
                } else if storage?.shared == true, storage?.mutable == true {
                    finding("pure-ambient", "read of shared mutable storage \(read.spelling)", at: read.site)
                } else if target(symbol)?.effect == true {
                    finding("pure-effect", "@Effect \(read.spelling) is forbidden in a pure stage", at: read.site)
                } else if graph.signals[symbol.usr] != nil {
                    let trusted = ![13, 19, 20, 21].contains(symbol.kind) || isTrusted(symbol)
                    uses.append(.signal(read, storage?.types ?? [], trusted: trusted))
                } else if [13, 19, 20, 21].contains(symbol.kind), !isTrusted(symbol) {
                    finding("pure-opaque", "cannot prove purity of \(read.spelling)", at: read.site)
                } else {
                    for type in storage?.types ?? [] {
                        uses.append(.value(type, read.site))
                    }
                }
            }
            for read in scope.referenceCaptures {
                uses.append(.reference(read.occurrence.symbol, read.site))
            }
            for call in scope.calls {
                let symbol = call.occurrence.symbol
                if isLocal(symbol), target(symbol) == nil {
                    continue
                }
                if call.use != nil {
                    finding("pure-use", "service access is forbidden in a pure stage", at: call.site)
                } else if target(symbol)?.effect == true {
                    finding("pure-effect", "@Effect \(call.spelling) is forbidden in a pure stage", at: call.site)
                } else if isTask(symbol) {
                    finding("pure-task", "unstructured Task is forbidden in a pure stage", at: call.site)
                } else if ambient(symbol) {
                    finding("pure-ambient", "ambient call \(call.spelling) in a pure stage", at: call.site)
                } else if !isTrusted(symbol) {
                    finding("pure-opaque", "cannot prove purity of \(call.spelling)", at: call.site)
                }
                if let type = call.view, symbol.kind == 22 {
                    uses.append(.value(type, call.site))
                }
            }
            // Parameters are checked at their call sites and locals where they are bound;
            // a closure stored in a property was built outside the proof.
            for value in scope.valueCalls {
                if let holder = value.holder, [19, 20, 21].contains(holder.kind), !isLocal(holder) {
                    finding("pure-opaque", "cannot prove purity of the closure stored in \(value.spelling)",
                            at: value.site)
                }
            }
            for (site, name) in scope.unresolved {
                finding("pure-opaque", "cannot resolve call to \(name)", at: site)
            }
            purityUsesByScope[scope.id] = uses
            return uses
        }

        func checkValue(
            _ type: Symbol, at site: Site, chain: [String], descends: Bool = true, visited: Set<String>
        ) {
            for type in graph.canonical(type) where !visited.contains(type.usr) {
                if type.kind == 11 {
                    // An alias declared outside the analysis is trusted unless it erases a class.
                    if ["s:s8AnyClassa", "s:s9AnyObjecta"].contains(type.usr) {
                        emit("pure-reference", "\(type.name) does not prove deep value semantics", at: site,
                             chain: chain)
                    }
                    continue
                }
                if [7, 8].contains(type.kind) {
                    emit("pure-reference", "\(type.name) does not prove deep value semantics", at: site, chain: chain)
                }
                if descends {
                    for field in graph.fields[type.usr] ?? [] {
                        checkValue(field, at: site, chain: chain, visited: visited.union([type.usr]))
                    }
                }
            }
        }

        /// Declarations whose execution the analysis has proven or exactly allowlisted.
        private func isTrusted(_ symbol: Symbol) -> Bool {
            let usr = symbol.usr
            if symbol.kind == 15 || Self.standardLibrary.contains(usr) || configuration.allowPureUSRs.contains(usr) {
                return true
            }
            let scope = target(symbol)
            if scope?.isOpaque == false {
                return true
            }
            let declared = declaredUSR(usr)
            if isGeneratedPipeMember(symbol) || Self.standardLibrary.contains(declared)
                || configuration.allowPureUSRs.contains(declared)
            {
                return true
            }
            if scope != nil {
                return false
            }
            // A requirement dispatches to witnesses outside the proof.
            if graph.requirements[symbol.usr] != nil {
                return false
            }
            let property = graph.accessors[symbol.usr] ?? symbol.usr
            if graph.storedProperties.contains(property) || graph.storage[property] != nil {
                return true
            }
            // Synthesized initializers run only the stored defaults reached from their call.
            return symbol.kind == 22 && graph.declaringOccurrence[symbol.usr]?.roles.contains(.implicit) == true
        }

        /// The property or subscript an accessor belongs to, from Swift's accessor mangling.
        private func declaredUSR(_ usr: String) -> String {
            for (accessor, declaration) in [("igZ", "ipZ"), ("vgZ", "vpZ"), ("vsZ", "vpZ"), ("ig", "ip"), ("is", "ip"),
                                            ("vg", "vp"), ("vs", "vp")] where usr.hasSuffix(accessor)
            {
                return usr.dropLast(accessor.count) + declaration
            }
            return usr
        }

        private func ambient(_ symbol: Symbol) -> Bool {
            let usr = symbol.usr
            return usr.hasPrefix("s:s5print") ||
                (["Date", "UUID"].contains(symbol.name) || ["init()", "now"].contains(symbol.name))
                && usr.contains("Foundation") && (usr.contains("4DateV") || usr.contains("4UUIDV"))
                // A generated snapshot stores the turn's injected instant. Its
                // return type also contains ContinuousClock in its USR.
                || symbol.name == "now" && usr.contains("ContinuousClock") && !isGeneratedPipeMember(symbol)
                || symbol.name.hasPrefix("random(") && ["s:Sa", "s:Sb", "s:Si", "s:Su", "s:s"]
                .contains(where: usr.hasPrefix)
                || usr == "c:objc(cs)NSUserDefaults(cpy)standardUserDefaults"
                || symbol.name == "standard" && usr.contains("UserDefaults")
                || usr == "c:objc(cs)NSFileManager(cpy)defaultManager"
                || usr == "c:objc(cs)NSNotificationCenter(cpy)defaultCenter"
        }

        /// Standard library and Core Graphics value operations with no ambient inputs, by
        /// exact USR. Generic entry points that call protocol witnesses or closures are safe
        /// because the analysis checks the witnesses of every analyzed type in play and the
        /// closures passed to them.
        private static let standardLibrary: Set<String> = [
            "c:@S@CGSize@FI@height",
            "c:@S@CGSize@FI@width",
            "s:14CoreFoundation7CGFloatV14integerLiteralACSi_tcfc",
            "s:14CoreFoundation7CGFloatV1moiyA2C_ACtFZ",
            "s:14CoreFoundation7CGFloatV1poiyA2C_ACtFZ",
            "s:14CoreFoundation7CGFloatV1soiyA2C_ACtFZ",
            "s:14CoreFoundation7CGFloatV9magnitudeACvp",
            "s:SD_16uniquingKeysWithSDyxq_Gqd__n_q_q__q_tqd_0_YKXEtqd_0_YKcSTRd__s5ErrorRd_0_x_q_t7ElementRtd__r0_lufc",
            "s:SF1sopyxxFZ",
            "s:SL1goiySbx_xtFZ",
            "s:SL1loiySbx_xtFZ",
            "s:SL2geoiySbx_xtFZ",
            "s:SQ2eeoiySbx_xtFZ",
            "s:SQsRi_zRi0_zrlE2neoiySbx_xtFZ",
            "s:STsE10compactMapySayqd__Gqd__Sg7ElementQzKXEKlF",
            "s:STsE6filterySay7ElementQzGSbACqd__YKXEqd__YKs5ErrorRd__lF",
            "s:STsE6reduceyqd__qd___qd__qd___7ElementQztKXEtKlF",
            "s:STsE7flatMapySay7ElementQyd__Gqd__ABQzKXEKSTRd__lF",
            "s:STsE8contains5whereS2b7ElementQzKXE_tKF",
            "s:Sa12arrayLiteralSayxGxd_tcfc",
            "s:Sa2peoiyySayxGz_ABtFZ",
            "s:Sa5countSivp",
            "s:Sa6appendyyxnF",
            "s:Sb1nopyS2bFZ",
            "s:Sb2aaoiyS2b_SbyKXKtKFZ",
            "s:Sb2oooiyS2b_SbyKXKtKFZ",
            "s:Si1moiyS2i_SitFZ",
            "s:Si1poiyS2i_SitFZ",
            "s:Si2peoiyySiz_SitFZ",
            "s:SlsE3mapySayqd__Gqd__7ElementQzqd_0_YKXEqd_0_YKs5ErrorRd_0_r0_lF",
            "s:SlsE7isEmptySbvp",
            "s:Slss16IndexingIteratorVyxG0B0RtzrlE04makeB0ACyF",
            "s:Sq3mapyqd_0_Sgqd_0_xqd__YKXEqd__YKs5ErrorRd__Ri_d_0_r0_lF",
            "s:Sq7flatMapyqd_0_SgABxqd__YKXEqd__YKs5ErrorRd__Ri_d_0_r0_lF",
            "s:s14_ArrayProtocolPsE6filterySay7ElementQzGSbAEqd__YKXEqd__YKs5ErrorRd__lF",
            "s:s16IndexingIteratorV4next7ElementQzSgyF",
            "s:s2qqoiyxxSgn_xyKXKtKRi_zlF",
            "s:s3maxyxx_xtSLRzlF",
            "s:s3minyxx_xtSLRzlF",
        ]
    }
#endif
