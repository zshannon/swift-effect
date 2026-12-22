import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct PipeMacro: ExtensionMacro, MemberAttributeMacro, MemberMacro {
    public static func expansion(
        of _: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard let structure = declaration.as(StructDeclSyntax.self) else { return [] }
        let conforms = hasDefaultInitializer(structure) ? "PipeRoot, DefaultPipe" : "PipeRoot"
        return try [ExtensionDeclSyntax("extension \(type.trimmed): \(raw: conforms) {}")]
    }

    public static func expansion(
        of _: AttributeSyntax,
        attachedTo _: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in _: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        guard let variable = member.as(VariableDeclSyntax.self), pipelineBinding(variable) != nil else { return [] }
        let names = variable.attributes.compactMap { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription }
        return [("MainActor", "@MainActor"), ("PipelineBuilder", "@PipelineBuilder")].compactMap { name, attribute in
            names.contains(name) ? nil : AttributeSyntax(stringLiteral: attribute)
        }
    }

    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard let structure = declaration.as(StructDeclSyntax.self) else {
            context.report(node, id: "notStruct", message: "@Pipe requires a struct.")
            return []
        }
        let model = PipeModel(context: context, structure: structure)
        guard model.valid else { return [] }
        return PipeExpansion(
            access: witnessAccess(structure.modifiers),
            generic: structure.genericParameterClause != nil,
            model: model
        ).members()
    }
}

private func hasDefaultInitializer(_ structure: StructDeclSyntax) -> Bool {
    let members = structure.memberBlock.members.map(\.decl)
    let initializers = members.compactMap { $0.as(InitializerDeclSyntax.self) }
    let access = witnessAccess(structure.modifiers)
    if !initializers.isEmpty || !access.isEmpty {
        // A defaulted argument allows a zero-argument call, but does not witness init().
        return initializers.contains { initializer in
            initializer.signature.parameterClause.parameters.isEmpty
                && initializer.signature.effectSpecifiers == nil
                && initializer.optionalMark == nil
                && initializer.genericParameterClause == nil
                && (access.isEmpty || access == witnessAccess(initializer.modifiers))
                && !initializer.modifiers.contains { ["private", "fileprivate"].contains($0.name.text) }
        }
    }

    return members.compactMap { $0.as(VariableDeclSyntax.self) }.allSatisfy { variable in
        if variable.modifiers.contains(where: { ["class", "static"].contains($0.name.text) }) {
            return true
        }
        return variable.bindings.allSatisfy { binding in
            if !isStored(binding) || binding.initializer != nil {
                return true
            }
            return variable.bindingSpecifier.text == "var" && binding.typeAnnotation?.type
                .is(OptionalTypeSyntax.self) == true
        }
    }
}

func isStored(_ binding: PatternBindingSyntax) -> Bool {
    switch binding.accessorBlock?.accessors {
    case .none:
        return true
    case let .accessors(accessors):
        return accessors.allSatisfy { ["didSet", "willSet"].contains($0.accessorSpecifier.text) }
    default:
        return false
    }
}

func pipelineBinding(_ variable: VariableDeclSyntax) -> PatternBindingSyntax? {
    guard let binding = variable.bindings.first, let type = binding.typeAnnotation?.type.trimmedDescription,
          ["some Pipeline", "some EffectSwiftPipe.Pipeline"].contains(type), !isStored(binding)
    else { return nil }
    return binding
}
