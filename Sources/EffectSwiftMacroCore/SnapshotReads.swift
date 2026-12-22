import SwiftSyntax

final class SnapshotReads: SyntaxVisitor {
    private var depth = 0
    private let parameters: Set<String>
    private let snapshot: String?

    var escapes: [Syntax] = []
    var mutations: [Syntax] = []
    var reads: [(PipeRead, Syntax)] = []

    init(closure: ClosureExprSyntax, fallback: String, reset: Bool) {
        let names: [String]
        var inoutParameter: Syntax?
        switch closure.signature?.parameterClause {
        case let .simpleInput(parameters):
            names = parameters.map(\.name.text)
        case let .parameterClause(clause):
            names = clause.parameters.map { ($0.secondName ?? $0.firstName).text }
            inoutParameter = clause.parameters.first { parameter in
                parameter.type?.tokens(viewMode: .sourceAccurate).contains { $0.tokenKind == .keyword(.inout) } == true
            }.map(Syntax.init)
        default:
            names = fallback == "$1" ? ["$0", "$1"] : [fallback]
        }
        parameters = Set(names.filter { $0 != "_" })
        snapshot = reset ? nil : names.last.flatMap { $0 == "_" ? nil : $0 }
        super.init(viewMode: .sourceAccurate)
        if let inoutParameter {
            mutations.append(inoutParameter)
        }
    }

    override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        depth += 1
        return .visitChildren
    }

    override func visitPost(_: ClosureExprSyntax) {
        depth -= 1
    }

    override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        depth += 1
        return .visitChildren
    }

    override func visitPost(_: FunctionDeclSyntax) {
        depth -= 1
    }

    override func visit(_ node: ClosureCaptureSyntax) -> SyntaxVisitorContinueKind {
        guard let snapshot else { return .skipChildren }
        if let initializer = node.initializer {
            // Initializers of capture entries are evaluated by the enclosing stage.
            depth -= 1
            walk(initializer.value)
            depth += 1
        } else if node.name.text == snapshot {
            escapes.append(Syntax(node))
        }
        return .skipChildren
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        guard node.baseName.text == snapshot else { return .skipChildren }
        if let member = node.parent?.as(MemberAccessExprSyntax.self), member.declName.id == node.id {
            return .skipChildren
        }
        escapes.append(Syntax(node))
        return .skipChildren
    }

    override func visit(_ node: InOutExprSyntax) -> SyntaxVisitorContinueKind {
        if parameterRoot(node.expression) {
            mutations.append(Syntax(node))
        }
        return .visitChildren
    }

    override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
        let expressions = Array(node.elements)
        for (left, right) in zip(expressions, expressions.dropFirst()) {
            let symbol = right.trimmedDescription
            if right.is(AssignmentExprSyntax.self) || right.is(BinaryOperatorExprSyntax.self)
                && symbol.hasSuffix("=") && !["==", "!=", "<=", ">=", "===", "!==", "~="].contains(symbol)
            {
                if parameterRoot(left) {
                    mutations.append(Syntax(left))
                }
            }
        }
        return .visitChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        var base = ExprSyntax(node)
        var members: [TokenSyntax] = []
        while let member = base.as(MemberAccessExprSyntax.self), let parent = member.base {
            members.append(member.declName.baseName)
            base = parent
        }
        guard let snapshot, base.as(DeclReferenceExprSyntax.self)?.baseName.text == snapshot else {
            return .visitChildren
        }
        guard members.allSatisfy({ $0.presence == .present && !$0.text.isEmpty }) else { return .skipChildren }
        members.reverse()
        let quiet = members.first?.text == "sample"
        if quiet {
            members.removeFirst()
        }
        if let call = node.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == node.id,
           members.count > 1
        {
            members.removeLast()
        }
        if let first = members.first, depth == 0 {
            reads.append((PipeRead(path: members.map { $0.text.filter { $0 != "`" } }, quiet: quiet), Syntax(first)))
        } else {
            escapes.append(Syntax(node))
        }
        return .skipChildren
    }

    private func parameterRoot(_ node: ExprSyntax) -> Bool {
        if let reference = node.as(DeclReferenceExprSyntax.self) {
            return parameters.contains(reference.baseName.text)
        }
        if let base = node.as(MemberAccessExprSyntax.self)?.base {
            return parameterRoot(base)
        }
        if let subscripted = node.as(SubscriptCallExprSyntax.self) {
            return parameterRoot(subscripted.calledExpression)
        }
        return false
    }
}
