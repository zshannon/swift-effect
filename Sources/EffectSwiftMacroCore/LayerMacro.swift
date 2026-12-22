import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct LayerMacro: ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo _: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard declaration.is(StructDeclSyntax.self) || declaration.is(ClassDeclSyntax.self)
            || declaration.is(EnumDeclSyntax.self) || declaration.is(ActorDeclSyntax.self)
        else {
            context.report(node, id: "notConcrete", message: "@Layer requires a concrete type.")
            return []
        }
        guard case let .argumentList(arguments) = node.arguments,
              let argument = arguments.first, let service = metatypeName(argument.expression)
        else {
            context.report(
                node,
                id: "noService",
                message: "@Layer requires a service type, for example @Layer(for: Time.self)."
            )
            return []
        }
        // Conformance may be declared on a separate extension. The return of self
        // checks the service witness in either form, including inherited conformance.
        let access = witnessAccess(declaration.modifiers)
        let isolation = declaration.is(ActorDeclSyntax.self) ? "nonisolated " : ""
        return try [ExtensionDeclSyntax(
            """
            extension \(type.trimmed): EffectLayer {
                \(raw: access)typealias Service = any \(raw: service)
                \(raw: access)\(raw: isolation)var asService: any \(raw: service) { self }
            }
            """
        )]
    }
}
