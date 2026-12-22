import SwiftSyntax
import SwiftSyntaxMacros

public struct EffectMacro: PeerMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard let function = declaration.as(FunctionDeclSyntax.self) else {
            context.report(node, id: "notFunction", message: "@Effect requires a function.")
            return []
        }
        if function.signature.effectSpecifiers?.asyncSpecifier == nil {
            context.report(function.name, id: "notAsync", message: "@Effect functions must be async.")
        }
        if let body = function.body {
            EffectCalls(context: context).walk(body)
        }
        return []
    }
}

final class EffectCalls<Context: MacroExpansionContext>: SyntaxVisitor {
    private let context: Context

    private static var taskMessage: String {
        "Use async let or a task group inside Effect."
    }

    init(context: Context) {
        self.context = context
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let callee = node.calledExpression
        if isTask(callee) {
            context.report(callee, id: "task", message: Self.taskMessage)
        } else if let member = callee.as(MemberAccessExprSyntax.self), let base = member.base, isTask(base) {
            switch member.declName.baseName.text {
            case "detached", "immediate", "immediateDetached", "init":
                context.report(callee, id: "task", message: Self.taskMessage)
            case "sleep":
                context.report(callee, id: "sleep", message: "Use try await use(Time.self).sleep(for:) inside @Effect.")
            default:
                break
            }
        } else if let member = callee.as(MemberAccessExprSyntax.self),
                  let base = member.base, escapesCancellation(member.declName.baseName.text, receiver: base)
        {
            context.report(callee, id: "escapingScheduler", message: "Use cancellable async operations inside Effect.")
        }
        return .visitChildren
    }

    private func escapesCancellation(_ method: String, receiver: ExprSyntax) -> Bool {
        var base = receiver
        var names: Set<String> = []
        while let member = base.as(MemberAccessExprSyntax.self), let parent = member.base {
            names.insert(member.declName.baseName.text)
            base = parent
        }
        if let call = base.as(FunctionCallExprSyntax.self) {
            return escapesCancellation(method, receiver: call.calledExpression)
        }
        if let reference = base.as(DeclReferenceExprSyntax.self) {
            names.insert(reference.baseName.text)
        }
        return names.contains("DispatchQueue") && method.hasPrefix("async")
            || names.contains("Timer") && ["scheduledTimer", "publish"].contains(method)
            || names.contains("NotificationCenter") && method == "addObserver"
            || names.contains("RunLoop")
            || names.contains("Thread") && method == "detachNewThread"
    }

    private func isTask(_ expression: ExprSyntax) -> Bool {
        if let generic = expression.as(GenericSpecializationExprSyntax.self) {
            return isTask(generic.expression)
        }
        if let member = expression.as(MemberAccessExprSyntax.self) {
            return member.base?.as(DeclReferenceExprSyntax.self)
                .map { ["_Concurrency", "Swift"].contains($0.baseName.text) } == true
                && member.declName.baseName.text == "Task"
        }
        return expression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Task"
    }
}
