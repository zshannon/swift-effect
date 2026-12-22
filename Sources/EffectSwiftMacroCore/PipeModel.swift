import SwiftSyntax
import SwiftSyntaxMacros

enum PipePrimitive: String {
    case carry = "Carry"
    case delay = "Delay"
    case effect = "Effect"
    case event = "Event"
    case input = "Input"
    case loop = "Loop"
    case map = "Map"
    case output = "Output"
    case pairwise = "Pairwise"
    case scan = "Scan"

    var declaresSignal: Bool {
        self != .loop && self != .effect
    }
}

struct PipeStage {
    let branches: [SyntaxIdentifier]
    let call: FunctionCallExprSyntax
    let kind: PipePrimitive
    let name: String

    var closureArguments: [LabeledExprSyntax] {
        var unlabeled = 0
        return call.arguments.filter { argument in
            switch argument.label?.text {
            case "animation": return kind == .output
            case "onReset": return kind == .scan
            case nil:
                unlabeled += 1
                switch kind {
                case .effect: return unlabeled == 1
                case .loop: return unlabeled == 2
                case .map, .output, .scan: return unlabeled == 3
                case .event:
                    return unlabeled == 3 || unlabeled == 2 && metatypeName(argument.expression) == nil
                default: return false
                }
            default: return false
            }
        }
    }

    var closures: [(closure: ClosureExprSyntax, label: String?)] {
        closureArguments.compactMap { argument in
            argument.expression.as(ClosureExprSyntax.self).map { ($0, argument.label?.text) }
        } + [call.trailingClosure].compactMap { $0 }.map { ($0, nil) }
            + call.additionalTrailingClosures.map { ($0.closure, $0.label.text) }
    }

    var emits: String? {
        path("emits")?.first
    }

    var hasClosureArgument: Bool {
        !closureArguments.isEmpty || call.trailingClosure != nil || !call.additionalTrailingClosures.isEmpty
    }

    var reset: String? {
        path("reset")?.first
    }

    var source: String? {
        path("of")?.first
    }

    func argument(_ label: String) -> LabeledExprSyntax? {
        call.arguments.first { $0.label?.text == label }
    }

    func path(_ label: String) -> [String]? {
        argument(label).flatMap { keyPathComponents($0.expression) }
    }
}

struct PipeSignal {
    let id: Int
    let stage: PipeStage
    var type: String

    var conditional: Bool {
        !stage.branches.isEmpty
    }

    var isPulse: Bool {
        stage.kind == .event || stage.kind == .pairwise
    }

    var isVoid: Bool {
        type == "Void" || type == "()" || type == "Swift.Void"
    }

    var name: String {
        stage.name
    }

    var snapshotType: String {
        if isPulse {
            return isVoid ? "Bool" : "\(type)?"
        }
        return type
    }
}

struct PipeRead: Hashable {
    let path: [String]
    let quiet: Bool
}

struct PipeModel<Context: MacroExpansionContext> {
    let context: Context
    var reads: [String: [PipeRead]] = [:]
    var signals: [String: PipeSignal] = [:]
    let stages: [PipeStage]
    var valid = true
    var writers: [String: String] = [:]

    init(context: Context, structure: StructDeclSyntax) {
        self.context = context
        let variables = structure.memberBlock.members.compactMap { $0.decl.as(VariableDeclSyntax.self) }
        var helpers: [String: AccessorBlockSyntax] = [:]
        for variable in variables {
            guard let binding = pipelineBinding(variable), let body = binding.accessorBlock else { continue }
            helpers[binding.pattern.trimmedDescription] = body
        }
        let visitor = PipeStages(helpers: helpers)
        if let body = helpers["body"] {
            visitor.walk(body)
        }
        stages = visitor.stages
        for parameter in structure.genericParameterClause?.parameters ?? [] {
            let name = parameter.name.text.filter { $0 != "`" }
            if generatedTypes.union(["Values"]).contains(name) {
                fail(
                    parameter.name,
                    "reservedGenericParameter",
                    "'\(name)' names a type @Pipe generates; rename the generic parameter."
                )
            }
        }
        for call in visitor.nested {
            fail(
                call,
                "stageStatement",
                "Write each stage as its own builder statement; choose stages with if or switch."
            )
        }
        for call in visitor.qualified {
            fail(call, "qualifiedStage", "Call pipeline stages unqualified, as builder statements.")
        }
        let directives = PipeStages(helpers: [:])
        for (_, helper) in helpers.sorted(by: { $0.key < $1.key }) {
            directives.walk(helper)
        }
        for directive in directives.directives {
            fail(
                directive,
                "conditionalCompilation",
                "Use an immutable let configuration and runtime if to gate pipeline stages. #if is supported inside stage closures."
            )
        }

        for variable in variables where variable.bindingSpecifier.text == "var" {
            if let stored = variable.bindings
                .first(where: isStored) ??
                (variable.modifiers.contains { $0.name.text == "static" } ? variable.bindings.first : nil)
            {
                fail(stored.pattern, "storedVar", "@Pipe configuration must use immutable let properties.")
            }
        }

        for stage in stages where stage.kind.declaresSignal {
            if signals[stage.name] != nil {
                fail(stage.call, "twoWriters", "Two stages declare '\(stage.name)'.")
                continue
            }
            if signals.count == 256 {
                fail(stage.call, "tooWide", "@Pipe supports at most 256 signals.")
            }
            if reservedNames.contains(stage.name) {
                fail(
                    stage.call,
                    "reservedName",
                    "'\(stage.name)' is generated on every snapshot or output; rename the signal."
                )
            }
            let type = stage.call.arguments.dropFirst().first.flatMap { metatypeName($0.expression) }
            if let type, generatedTypes.contains(type) {
                fail(stage.call, "reservedType", "'\(type)' names a type @Pipe generates; qualify or rename it.")
            }
            signals[stage.name] = PipeSignal(id: signals.count, stage: stage, type: type ?? "Void")
            writers[stage.name] = stage.name
        }

        func resolve(_ name: String, visited: Set<String>) -> String? {
            guard let signal = signals[name], !visited.contains(name) else { return nil }
            guard signal.stage.kind == .pairwise else { return signal.type }
            guard let source = signal.stage.source,
                  let type = resolve(source, visited: visited.union([name]))
            else { return nil }
            return "PipePair<\(type)>"
        }
        for stage in stages where stage.kind == .pairwise {
            if let type = resolve(stage.name, visited: []) {
                signals[stage.name]?.type = type
            } else {
                fail(stage.call, "noEvent", "Pairwise requires a declared source.")
            }
        }

        var emitted: Set<String> = []
        for stage in stages {
            guard let event = stage.emits else { continue }
            guard let signal = signals[event], signal.stage.kind == .event else {
                fail(stage.call, "noEvent", "'\(event)' must be declared as an Event.")
                continue
            }
            if !signal.stage.hasClosureArgument, emitted.insert(event).inserted {
                writers[event] = stage.name
            } else {
                fail(stage.call, "twoWriters", "Two stages can fire '\(event)'.")
            }
            checkAvailability(signal, at: stage.call, in: stage)
        }

        var loops: Set<String> = []
        for stage in stages {
            if stage.kind == .loop, !loops.insert(stage.name).inserted {
                fail(stage.call, "twoLoops", "Two Loop stages target '\(stage.name)'.")
            }
            validate(stage)
        }

        guard valid else { return }
        var stack: [String] = []
        var visited: Set<String> = []
        for stage in stages where stage.kind.declaresSignal {
            if let cycle = findCycle(from: stage.name, stack: &stack, visited: &visited) {
                fail(stage.call, "cycle", "Instantaneous pipe cycle: \(cycle.joined(separator: " -> ")).")
                return
            }
        }
        for stage in stages where stage.kind == .loop {
            if reads[wireKey(stage), default: []].contains(where: {
                depends($0.path[0], on: stage.name, visited: [])
            }) {
                fail(stage.call, "loopReport", "Loop cannot read '\(stage.name)' or a signal downstream of it.")
            }
        }
    }

    func isSendable(_ signal: PipeSignal) -> Bool {
        switch signal.stage.kind {
        case .input, .carry:
            true
        case .event:
            writers[signal.name] == signal.name && !signal.stage.hasClosureArgument
        default:
            false
        }
    }

    func wireKey(_ stage: PipeStage) -> String {
        stage.kind == .loop ? "Loop:" + stage.name : stage.name
    }

    private func depends(_ name: String, on target: String, visited: Set<String>) -> Bool {
        if name == target {
            return true
        }
        guard !visited.contains(name), let writer = writers[name] else { return false }
        let visited = visited.union([name])
        if let stage = signals[writer]?.stage, stage.kind == .delay, let source = stage.source {
            return depends(source, on: target, visited: visited)
        }
        // A Loop's target takes the value the Loop computes from its reads, a turn later.
        let loop = reads["Loop:" + name, default: []]
        return (reads[writer, default: []] + loop).contains { depends($0.path[0], on: target, visited: visited) }
    }

    private mutating func checkAvailability(
        _ signal: PipeSignal,
        at node: some SyntaxProtocol,
        in stage: PipeStage
    ) {
        if !stage.branches.starts(with: signal.stage.branches) {
            fail(node, "conditionalRead", "'\(signal.name)' is available only within its pipeline branch.")
        }
    }

    private mutating func fail(_ node: some SyntaxProtocol, _ id: String, _ message: String) {
        valid = false
        context.report(node, id: id, message: message)
    }

    private func findCycle(
        from signal: String,
        stack: inout [String],
        visited: inout Set<String>
    ) -> [String]? {
        if let start = stack.firstIndex(of: signal) {
            return Array(stack[start...]) + [signal]
        }
        guard visited.insert(signal).inserted else { return nil }
        stack.append(signal)
        defer { stack.removeLast() }
        for read in reads[signal, default: []] {
            if let writer = writers[read.path[0]],
               let cycle = findCycle(from: writer, stack: &stack, visited: &visited)
            {
                return cycle
            }
        }
        return nil
    }

    private mutating func validate(_ stage: PipeStage) {
        let kind = stage.kind
        let call = stage.call
        if kind == .scan || kind == .effect {
            let policies = call.arguments.filter { ["reset", "survives"].contains($0.label?.text ?? "") }
            if policies.count != 1 {
                fail(
                    call.calledExpression,
                    "missingReset",
                    "\(kind.rawValue) requires exactly one of reset: or survives:."
                )
            }
        }

        var dependencies: [PipeRead] = []
        var readsNow = false
        var readsUnknown = false
        if let reset = stage.reset {
            if let event = signals[reset], event.stage.kind == .event, event.isVoid {
                checkAvailability(event, at: call, in: stage)
                if kind != .effect {
                    dependencies.append(PipeRead(path: [reset], quiet: false))
                }
            } else {
                fail(call, "noEvent", "Reset '\(reset)' must be declared as a Void Event.")
            }
        }

        if let source = stage.source, let signal = signals[source] {
            checkAvailability(signal, at: call, in: stage)
            if kind == .delay {
                if ![.input, .map, .scan].contains(signal.stage.kind) {
                    fail(call, "invalidDelaySource", "Delay must capture an Input, Map, or Scan level.")
                }
            } else if kind == .pairwise {
                if signal.stage.kind == .delay {
                    fail(
                        stage.argument("of")?.expression ?? ExprSyntax(call),
                        "delayTrigger",
                        "Pairwise cannot trigger on Delay."
                    )
                } else if signal.stage.kind == .carry || signal.stage.kind == .output {
                    fail(call, "noEvent", "Pairwise requires a level or event source.")
                }
                dependencies.append(PipeRead(path: [source], quiet: false))
            }
        } else if kind == .delay {
            fail(call, "invalidDelaySource", "Delay requires a declared level source.")
        }

        if kind == .effect {
            if let signal = signals[stage.name], signal.stage.kind != .carry, signal.stage.kind != .output {
                if signal.stage.kind == .delay {
                    fail(
                        stage.argument("on")?.expression ?? ExprSyntax(call),
                        "delayTrigger",
                        "Effect cannot trigger on Delay."
                    )
                }
                checkAvailability(signal, at: call, in: stage)
            } else {
                fail(call, "noEvent", "Effect requires a declared event or level trigger.")
            }
        }
        if let target = kind == .loop ? stage.name : stage.path("sends")?.first {
            if let signal = signals[target], isSendable(signal), signal.stage.kind != .carry {
                checkAvailability(signal, at: call, in: stage)
            } else {
                fail(call, "sendTarget", "'\(target)' must be an external Input or Event.")
            }
        }

        for argument in stage.closureArguments where !argument.expression.is(ClosureExprSyntax.self) {
            if argument.label?.text == "animation", argument.expression.is(NilLiteralExprSyntax.self) {
                continue
            }
            fail(
                argument.expression,
                "inlineStageClosure",
                "\(kind.rawValue) requires an inline closure at this argument."
            )
        }

        for (closure, argument) in stage.closures {
            if kind == .effect {
                EffectCalls(context: context).walk(closure.statements)
            }
            let fallback = argument == "animation" ? "$0" :
                (kind == .scan || kind == .effect && signals[stage.name]?.isVoid == false ? "$1" : "$0")
            let visitor = SnapshotReads(closure: closure, fallback: fallback, reset: argument == "onReset")
            visitor.walk(closure.statements)
            for node in visitor.mutations {
                fail(node, "inoutStage", "Pipe stages return values without mutating their parameters.")
            }
            for escape in visitor.escapes {
                fail(escape, "snapshotEscape", "Read an individual snapshot field directly.")
            }
            for (read, node) in visitor.reads {
                let name = read.path[0]
                if name == "now", !read.quiet {
                    if kind == .output || kind == .map {
                        fail(node, "outputReadsNow", "\(kind.rawValue) cannot read turn.now.")
                    }
                    readsNow = readsNow || argument == nil
                    continue
                }
                guard let signal = signals[name], signal.stage.kind != .output,
                      !["_frame", "_snapshot", "_turn"].contains(name)
                else {
                    let projection = read.quiet ? "turn.sample" : "turn"
                    readsUnknown = true
                    context.report(
                        node,
                        id: "unknownSnapshotField",
                        message: "Unknown snapshot field '\(name)' on \(projection)."
                    )
                    // Preserve the generated schema so the editor can still type-check the surrounding pipe.
                    continue
                }
                checkAvailability(signal, at: node, in: stage)
                if signal.stage.kind == .carry {
                    if kind != .effect || read.quiet {
                        fail(node, "carryRead", "Only Effect snapshots can read Carry '\(name)'.")
                    }
                } else if signal.isPulse, [.map, .output].contains(kind) || read.quiet {
                    fail(node, "outputReadsEvent", "A level cannot read or sample the pulse '\(name)'.")
                } else {
                    dependencies.append(read)
                }
            }
        }
        // An unknown field already explains a Scan that reads nothing else.
        if kind == .scan, readsNow, !readsUnknown, !dependencies.contains(where: { !$0.quiet }) {
            fail(call, "nowOnlyScan", "Scan wakes only when a signal it reads changes; turn.now alone never runs it.")
        }
        if kind != .effect {
            var seen = Set<PipeRead>()
            reads[wireKey(stage)] = dependencies.filter { seen.insert($0).inserted }
        }
    }
}

private final class PipeStages: SyntaxVisitor {
    private var activeHelpers: Set<String> = ["body"]
    private var branches: [SyntaxIdentifier] = []
    private let helpers: [String: AccessorBlockSyntax]

    var directives: [IfConfigDeclSyntax] = []
    /// Stage calls nested in another expression, such as a ternary.
    var nested: [FunctionCallExprSyntax] = []
    /// Stage calls qualified with `self.` or `Self.`.
    var qualified: [FunctionCallExprSyntax] = []
    var stages: [PipeStage] = []

    init(helpers: [String: AccessorBlockSyntax]) {
        self.helpers = helpers
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        let name = node.baseName.text
        guard let helper = helpers[name], activeHelpers.insert(name).inserted else { return .skipChildren }
        walk(helper)
        activeHelpers.remove(name)
        return .skipChildren
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if let member = node.calledExpression.as(MemberAccessExprSyntax.self),
           PipePrimitive(rawValue: member.declName.baseName.text) != nil,
           ["self", "Self"].contains(member.base?.trimmedDescription)
        {
            qualified.append(node)
            return .skipChildren
        }
        let function = node.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text
        if let function, let kind = PipePrimitive(rawValue: function),
           let first = node.arguments.first, let name = keyPathComponents(first.expression)?.first
        {
            if node.parent?.is(CodeBlockItemSyntax.self) == true {
                stages.append(PipeStage(branches: branches, call: node, kind: kind, name: name))
            } else {
                nested.append(node)
            }
        }
        return .skipChildren
    }

    override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind {
        directives.append(node)
        return .skipChildren
    }

    override func visit(_ node: IfExprSyntax) -> SyntaxVisitorContinueKind {
        branches.append(node.body.id)
        walk(node.body)
        branches.removeLast()
        if let alternative = node.elseBody {
            branches.append(alternative._syntaxNode.id)
            walk(alternative._syntaxNode)
            branches.removeLast()
        }
        return .skipChildren
    }

    override func visit(_ node: SwitchExprSyntax) -> SyntaxVisitorContinueKind {
        walk(node.cases)
        return .skipChildren
    }

    override func visit(_ node: SwitchCaseSyntax) -> SyntaxVisitorContinueKind {
        branches.append(node.id)
        walk(node.statements)
        branches.removeLast()
        return .skipChildren
    }

    override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        .skipChildren
    }

    override func visit(_: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        .skipChildren
    }
}

/// Types @Pipe nests in the pipe, which shadow a signal type of the same name.
private let generatedTypes: Set<String> = [
    "EffectSnapshot", "Frame", "Inputs", "Outputs", "SampleFrame", "Signals", "Snapshot",
]

/// Members the generated Snapshot and Outputs declare.
private let reservedNames: Set<String> = ["now", "sample", "values"]

private func keyPathComponents(_ expression: ExprSyntax) -> [String]? {
    guard let path = expression.as(KeyPathExprSyntax.self) else { return nil }
    let components = path.components
        .compactMap {
            $0.component.as(KeyPathPropertyComponentSyntax.self)?.declName.baseName.text
                .filter { $0 != "`" }
        }
    return components.count == path.components.count ? components : nil
}
