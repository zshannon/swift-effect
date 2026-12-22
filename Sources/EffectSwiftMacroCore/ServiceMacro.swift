import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct ServiceMacro: PeerMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard let service = declaration.as(ProtocolDeclSyntax.self) else {
            context.report(node, id: "notProtocol", message: "@Service requires a protocol.")
            return []
        }

        let name = service.name.text
        var valid = true
        func fail(_ node: some SyntaxProtocol, _ id: String, _ message: String) {
            valid = false
            context.report(node, id: id, message: message)
        }

        if service.inheritanceClause?.inheritedTypes.contains(where: {
            ["Sendable", "Swift.Sendable"].contains($0.type.trimmedDescription)
        }) != true {
            fail(service.name, "notSendable", "@Service protocols must inherit Sendable.")
        }
        if service.genericWhereClause != nil {
            fail(service.name, "selfRequirement", "@Service cannot constrain Self.")
        }

        let members = service.memberBlock.members.map(\.decl)
        let methods = members.compactMap { $0.as(FunctionDeclSyntax.self) }
        let overloads = Dictionary(grouping: methods, by: \.name.text)
        var requirements: [Requirement] = []
        for member in members {
            if member.is(AssociatedTypeDeclSyntax.self) {
                fail(member, "associatedType", "@Service cannot require an associated type.")
            } else if member.is(InitializerDeclSyntax.self) {
                fail(member, "initializer", "@Service cannot require an initializer.")
            } else if member.is(SubscriptDeclSyntax.self) {
                fail(member, "subscript", "@Service cannot require a subscript.")
            } else if let variable = member.as(VariableDeclSyntax.self) {
                for binding in variable.bindings {
                    guard let identifier = binding.pattern.as(IdentifierPatternSyntax.self),
                          let type = binding.typeAnnotation?.type
                    else { continue }
                    if let diagnostic = invalidModifier(variable.modifiers) {
                        fail(variable, diagnostic.0, diagnostic.1)
                    } else if case let .accessors(accessors) = binding.accessorBlock?.accessors {
                        if let setter = accessors.first(where: { $0.accessorSpecifier.text != "get" }) {
                            fail(setter, "setter", "@Service properties must be read-only.")
                        } else if let diagnostic = invalidType(type) {
                            fail(type, diagnostic.0, diagnostic.1)
                        } else if let getter = accessors.first {
                            requirements.append(Requirement(
                                attributes: variable.attributes.trimmedDescription,
                                effects: getter.effectSpecifiers?.trimmedDescription ?? "",
                                isProperty: true,
                                label: identifier.identifier.text,
                                node: Syntax(identifier),
                                parameters: [],
                                result: type.trimmedDescription,
                                signature: "var \(identifier.trimmedDescription): \(type.trimmedDescription) { \(getter.trimmedDescription)",
                                witness: identifier.identifier.text
                            ))
                        }
                    }
                }
            } else if let method = member.as(FunctionDeclSyntax.self) {
                if let diagnostic = invalidModifier(method.modifiers) {
                    fail(method.name, diagnostic.0, diagnostic.1)
                    continue
                }
                if method.genericParameterClause != nil || method.genericWhereClause != nil {
                    fail(method.name, "generic", "@Service cannot require a generic method.")
                    continue
                }
                let signature = method.signature
                let parameters = Array(signature.parameterClause.parameters)
                let types = parameters.map(\.type) + [
                    signature.returnClause?.type,
                    signature.effectSpecifiers?.throwsClause?.type,
                ].compactMap { $0 }
                if let invalid = types.lazy.compactMap({ type in invalidType(type).map { (type, $0) } }).first {
                    fail(invalid.0, invalid.1.0, invalid.1.1)
                    continue
                }
                if let parameter = parameters.first(where: { $0.ellipsis != nil }) {
                    fail(
                        parameter,
                        "variadic",
                        "@Service cannot forward variadic arguments through a closure. Use an array parameter."
                    )
                    continue
                }
                if let parameter = parameters.first(where: { $0.type.trimmedDescription.hasPrefix("inout ") }) {
                    fail(parameter, "inout", "@Service cannot require an inout parameter.")
                    continue
                }

                let base = method.name.text
                let labels = parameters.map(\.firstName.text)
                let suffix = labels.filter { $0 != "_" }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
                let label = overloads[base, default: []].count > 1 ? base + suffix : base
                let witness = base + "(" + labels.map { "\($0):" }.joined() + ")"
                let replacements = parameters.enumerated().map { index, parameter in
                    var parameter = parameter
                    parameter.secondName = .identifier("argument\(index)", leadingTrivia: .space)
                    return parameter.trimmedDescription
                }
                let effects = signature.effectSpecifiers?.trimmedDescription ?? ""
                let returns = signature.returnClause.map { " \($0.trimmedDescription)" } ?? ""
                requirements.append(Requirement(
                    attributes: method.attributes.trimmedDescription,
                    effects: effects,
                    isProperty: false,
                    label: label,
                    node: Syntax(method.name),
                    parameters: parameters.map(\.type),
                    result: signature.returnClause?.type.trimmedDescription ?? "Void",
                    signature: "func \(method.name.trimmedDescription)(\(replacements.joined(separator: " ")))\(effects.isEmpty ? "" : " " + effects)\(returns)",
                    witness: witness
                ))
            }
        }
        var labels: Set<String> = []
        for requirement in requirements where !labels.insert(requirement.label).inserted {
            fail(
                requirement.node,
                "overload",
                "@Service requirements produce the same closure label: \(requirement.label)."
            )
        }
        guard valid else { return [] }

        requirements.sort { $0.label < $1.label }
        let access = witnessAccess(service.modifiers)
        let layer = name + "Layer"
        let peerAccess = service.modifiers.first { ["fileprivate", "private"].contains($0.name.text) }
            .map { "\($0.name.text) " } ?? access
        let inherited = service.attributes.map(\.trimmedDescription).filter { $0 == "@MainActor" }
        let recordable = node.arguments?.as(LabeledExprListSyntax.self)?.first {
            $0.label?.text == "recordable"
        }
        let canRecord = recordable?.expression.as(BooleanLiteralExprSyntax.self)?.literal.tokenKind != .keyword(.false)
            && requirements.allSatisfy(\.canRecord)
        let conformance = canRecord ? "RecordableLayer" : "EffectLayer"
        let metadata = requirements.map { "\"\($0.label)\": \"\($0.witness)\"" }.joined(separator: ", ")
        let storage = requirements
            .map { "private let _\($0.label): (\($0.closureType(mainActor: !inherited.isEmpty)))?" }
        let initializer = requirements
            .map { "\($0.escapedLabel): (\($0.closureType(mainActor: !inherited.isEmpty)))? = nil" }
        let assignments = requirements.map { "self._\($0.label) = \($0.escapedLabel)" }
        let witnesses = requirements.map { requirement in
            """
            \(requirement.attributes)
            \(access)\(requirement.signature) {
                guard let _\(requirement.label) else {
                    EffectFault.unimplemented("\(name).\(requirement.witness)", in: "\(layer)", label: "\(requirement.label)")
                }
                return \(requirement.invocation)
            }
            \(requirement.isProperty ? "}" : "")
            """
        }
        let recording: String
        if canRecord {
            recording = """
            \(access)enum Call: Equatable, Sendable {
                \(requirements.map(\.callCase).joined(separator: "\n"))
            }
            \(access)static func recording(_ record: @escaping @Sendable (Call) -> Void) -> Self {
                Self(\(requirements.map(\.recorder).joined(separator: ", ")))
            }
            """
        } else {
            recording = ""
        }

        return [
            """
            \(raw: inherited.joined(separator: "\n"))
            \(raw: peerAccess)struct \(raw: layer): \(raw: service.name.trimmedDescription), \(raw: conformance) {
                \(raw: access)typealias Service = any \(raw: service.name.trimmedDescription)
                \(raw: access)var asService: any \(raw: service.name.trimmedDescription) { self }
                \(raw: access)static let requirements: [String: String] = [\(raw: metadata.isEmpty ? ":" : metadata)]
                \(raw: access)static let service = "\(raw: name)"
                \(raw: storage.joined(separator: "\n"))

                \(raw: access)init(\(raw: initializer.joined(separator: ", "))) {
                    \(raw: assignments.joined(separator: "\n"))
                }
                \(raw: witnesses.joined(separator: "\n"))
                \(raw: recording)
            }
            """,
        ]
    }
}

private struct Requirement {
    let attributes: String
    let effects: String
    let isProperty: Bool
    let label: String
    let node: Syntax
    let parameters: [TypeSyntax]
    let result: String
    let signature: String
    let witness: String

    var arguments: String {
        parameters.indices.map { "argument\($0)" }.joined(separator: ", ")
    }

    var callCase: String {
        "case \(escapedLabel)\(parameters.isEmpty ? "" : "(" + parameterTypes + ")")"
    }

    var canRecord: Bool {
        !isProperty && !effects.contains("throws") && ["Void", "Swift.Void", "()"].contains(result)
            && parameters.allSatisfy(isRecordablePayload)
    }

    var escapedLabel: String {
        "`\(label)`"
    }

    var invocation: String {
        let prefix = (effects.contains("throws") ? "try " : "") + (effects.contains("async") ? "await " : "")
        return "\(prefix)_\(label)(\(arguments))"
    }

    var parameterTypes: String {
        parameters.map(\.trimmedDescription).joined(separator: ", ")
    }

    var recorder: String {
        let inputs = parameters.isEmpty ? "" : "\(arguments) in "
        let payload = parameters.isEmpty ? "" : "(\(arguments))"
        return "\(label): { \(inputs)record(.\(escapedLabel)\(payload)) }"
    }

    func closureType(mainActor: Bool) -> String {
        let isolation = mainActor || attributes.contains("@MainActor") ? "@MainActor " : ""
        return "\(isolation)@Sendable (\(parameterTypes))\(effects.isEmpty ? "" : " " + effects) -> \(result)"
    }
}

private func invalidModifier(_ modifiers: DeclModifierListSyntax) -> (String, String)? {
    if modifiers.contains(where: { ["static", "class"].contains($0.name.text) }) {
        return ("static", "@Service requirements must be instance members.")
    }
    if modifiers.contains(where: { $0.name.text == "mutating" }) {
        return ("mutating", "@Service requirements cannot be mutating.")
    }
    return nil
}

private func invalidType(_ type: TypeSyntax) -> (String, String)? {
    let tokens = type.tokens(viewMode: .sourceAccurate).map(\.tokenKind)
    if tokens.contains(.keyword(.Self)) {
        return ("selfRequirement", "@Service requirements cannot refer to Self.")
    }
    if tokens.contains(.keyword(.some)) {
        return ("some", "@Service requirements must name a concrete or existential type, not some.")
    }
    return nil
}

/// Leave nominal type conformances to the compiler, including inside containers.
private func isRecordablePayload(_ type: TypeSyntax) -> Bool {
    !type.tokens(viewMode: .sourceAccurate).contains {
        switch $0.tokenKind {
        case .arrow, .keyword(.any), .keyword(.Any):
            true
        default:
            false
        }
    }
}
