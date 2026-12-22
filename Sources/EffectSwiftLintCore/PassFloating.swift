#if os(macOS)
    extension Analyzer {
        /// Standard library and concurrency APIs that run a closure argument before they
        /// return, or as a child task the caller awaits, so cancellation still reaches it.
        private static let structuredClosureFunctions: Set<String> = [
            "s:12_Concurrency13withTaskGroup2of9returning9isolation4bodyq_xm_q_mScA_pSgYiq_ScGyxGzYaXEtYas8SendableRzr0_lF",
            "s:12_Concurrency19DiscardingTaskGroupV03addC08priority9operationyScPSg_yyYaYAcntF",
            "s:12_Concurrency21withThrowingTaskGroup2of9returning9isolation4bodyq_xm_q_mScA_pSgYiq_Scgyxs5Error_pGzYaKXEtYaKs8SendableRzr0_lF",
            "s:12_Concurrency23withDiscardingTaskGroup9returning9isolation4bodyxxm_ScA_pSgYixAA0cdE0VzYaXEtYalF",
            "s:12_Concurrency27withTaskCancellationHandler9operation8onCancelxxyYaq_YKYCXE_yyXEtYaq_YKs5ErrorR_r0_lF",
            "s:12_Concurrency9TaskLocalC9withValue_9operation4file4lineqd__x_qd__yKXESSSutKlF",
            "s:12_Concurrency9TaskLocalC9withValue_9operation4file4lineqd__x_qd__yYaKYCXESSSutYaKlF",
            "s:SD7merging_16uniquingKeysWithSDyxq_GACn_q_q__q_tqd__YKXEtqd__YKs5ErrorRd__lF",
            "s:SD_16uniquingKeysWithSDyxq_Gqd__n_q_q__q_tqd_0_YKXEtqd_0_YKcSTRd__s5ErrorRd_0_x_q_t7ElementRtd__r0_lufc",
            "s:STsE10compactMapySayqd__Gqd__Sg7ElementQzKXEKlF",
            "s:STsE6filterySay7ElementQzGSbACqd__YKXEqd__YKs5ErrorRd__lF",
            "s:STsE6reduceyqd__qd___qd__qd___7ElementQztKXEtKlF",
            "s:STsE7flatMapySay7ElementQyd__Gqd__ABQzKXEKSTRd__lF",
            "s:STsE7forEachyyy7ElementQzKXEKF",
            "s:STsE8contains5whereS2b7ElementQzKXE_tKF",
            "s:ScG7addTask8priority9operationyScPSg_xyYaYAcntF",
            "s:Scg7addTask8priority9operationyScPSg_xyYaKYAcntF",
            "s:Sci12_ConcurrencyE6reduceyqd__qd___qd__qd___7ElementQztYaKXEtYaKlF",
            "s:SlsE3mapySayqd__Gqd__7ElementQzqd_0_YKXEqd_0_YKs5ErrorRd_0_r0_lF",
            "s:Sq3mapyqd_0_Sgqd_0_xqd__YKXEqd__YKs5ErrorRd__Ri_d_0_r0_lF",
            "s:Sq7flatMapyqd_0_SgABxqd__YKXEqd__YKs5ErrorRd__Ri_d_0_r0_lF",
        ]

        func checkStructuredConcurrency(_ root: Scope) {
            var visited: Set<String> = []
            func walk(_ scope: Scope, path: [String]) {
                guard visited.insert(scope.id).inserted else { return }
                let path = chain(scope, from: path)
                for call in scope.calls {
                    let symbol = call.occurrence.symbol
                    if isTask(symbol) {
                        emit("floating-task", "unstructured Task inside Effect", at: call.site, chain: path)
                    } else if isEscapingScheduler(symbol, spelling: call.spelling) {
                        emit("escaping-scheduler", "\(call.spelling) escapes Effect cancellation",
                             at: call.site, chain: path)
                    }
                }
                // An external API can keep a closure and run it after the effect is cancelled,
                // whether the closure is a literal, a named function, or a value that holds one.
                for argument in scope.closureArguments where !isAnalyzed(argument.callee) && !isTask(argument.callee)
                    && !Self.structuredClosureFunctions.contains(argument.callee.usr) && holdsClosure(argument)
                {
                    emit("escaping-scheduler", "\(argument.spelling) may run its closure after Effect cancellation",
                         at: argument.site, chain: path)
                }
                for next in targets(scope) {
                    walk(next, path: path)
                }
            }
            walk(root, path: [])
        }

        private func isAnalyzed(_ symbol: Symbol) -> Bool {
            target(symbol) != nil || graph.declaringOccurrence[symbol.usr] != nil
        }

        /// A closure literal, a function, a variable, parameter, or property declared to
        /// hold a closure, or a call that returns one.
        private func holdsClosure(_ argument: ClosureArgument) -> Bool {
            guard let value = argument.value else { return true }
            if argument.valueIsResult {
                return graph.functionValues.contains(value.usr)
            }
            return [12, 16, 17, 18].contains(value.kind) || graph.functionValues.contains(value.usr)
        }

        private func isEscapingScheduler(_ symbol: Symbol, spelling: String) -> Bool {
            let usr = symbol.usr
            return (usr.contains("DispatchQueue") || usr.contains("OS_dispatch_queue")) && spelling.hasPrefix("async")
                || (usr.contains("NSTimer") || usr.contains("5Timer")) && ["publish", "scheduledTimer"]
                .contains(spelling)
                || usr.contains("NotificationCenter") && spelling == "addObserver"
                || usr.contains("NSRunLoop") || usr.contains("Foundation7RunLoop")
                || usr.contains("Thread") && spelling == "detachNewThread"
        }

        func checkFloating(_ scope: Scope) {
            let path = chain(scope, from: [])
            for call in scope.calls {
                if call.discarded && isTask(call.occurrence.symbol) {
                    // Throwing initializers have no @discardableResult under SE-0520.
                    // Report the non-throwing spelling here even for explicit discards.
                    if !call.throwingTask {
                        emit("floating-task", "discarded unstructured Task", at: call.site, chain: path)
                    }
                } else if let callee = target(call.occurrence.symbol), callee.effect,
                          (call.discarded && callee.returnsEffect) ||
                          (callee.isAsync && !call.awaited && !call.implicit)
                {
                    emit("floating-effect", "unobserved @Effect call \(call.spelling)", at: call.site, chain: path)
                }
            }
            for read in scope.reads where read.discarded && target(read.occurrence.symbol)?.effect == true {
                emit("floating-effect", "discarded @Effect value \(read.spelling)", at: read.site, chain: path)
            }
            for site in scope.snapshotEscapes {
                emit("snapshotEscape", "pass a plain value from the snapshot; the snapshot cannot escape",
                     at: site, chain: path)
            }
        }
    }
#endif
