import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

struct EffectDiagnostic: DiagnosticMessage {
    let id: String
    let message: String

    var diagnosticID: MessageID {
        MessageID(domain: "EffectSwift", id: id)
    }

    var severity: DiagnosticSeverity {
        .error
    }
}

extension MacroExpansionContext {
    func report(_ node: some SyntaxProtocol, id: String, message: String) {
        diagnose(Diagnostic(node: Syntax(node), message: EffectDiagnostic(id: id, message: message)))
    }
}

/// The access a generated witness needs; an open type's witnesses are public.
func witnessAccess(_ modifiers: DeclModifierListSyntax) -> String {
    modifiers.first { ["open", "package", "public"].contains($0.name.text) }
        .map { $0.name.text == "open" ? "public " : "\($0.name.text) " } ?? ""
}

func metatypeName(_ expression: ExprSyntax) -> String? {
    guard let member = expression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "self" else {
        return nil
    }
    return member.base?.trimmedDescription
}
