import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

struct PipeExpansion<Context: MacroExpansionContext> {
    let access: String
    let generic: Bool
    let model: PipeModel<Context>

    private var levels: [PipeSignal] {
        signals.filter { !$0.isPulse && ![.carry, .output].contains($0.stage.kind) }
    }

    private var outputSignals: [PipeSignal] {
        signals.filter { $0.stage.kind == .output }
    }

    private var signals: [PipeSignal] {
        model.signals.values.sorted { $0.id < $1.id }
    }

    func members() -> [DeclSyntax] {
        let frame: DeclSyntax = """
        \(raw: access)nonisolated struct Frame: PipeFrame {
            \(raw: signals.flatMap(frameFields).sorted().joined(separator: "\n"))

            \(raw: access)init() {}

            \(raw: access)mutating func clearEvents() {
                \(raw: signals.filter(\.isPulse).map { "\(identifier($0.name)) = nil" }.joined(separator: "\n"))
            }
        }
        """
        let snapshots = snapshots()
        return [
            frame,
            snapshots.sample,
            snapshots.pure,
            snapshots.effect,
            addressSpace("Inputs", signals: signals.filter { model.isSendable($0) }),
            addressSpace("Signals", signals: signals),
            outputs(),
            wiring(),
        ]
    }

    private func addressSpace(_ name: String, signals: [PipeSignal]) -> DeclSyntax {
        let addressProperties = signals.sorted { $0.name < $1.name }.map { signal in
            let kind = signal.stage.kind
            let name = identifier(signal.name)
            if kind == .pairwise {
                let value = model.signals[signal.stage.source ?? ""]?.type ?? "Void"
                return """
                \(access)var \(name): PairSlot<Frame, \(value)> {
                    PairSlot(history: \(keyPath("_history_" + signal.name)), id: \(signal.id), path: \(keyPath(signal.name)))
                }
                """
            }
            let type = kind == .event ? "EventSlot" : kind == .carry ? "CarrySlot" : "Slot"
            return """
            \(access)var \(name): \(type)<Frame, \(signal.type)> {
                \(type)(id: \(signal.id), path: \(keyPath(signal.name)))
            }
            """
        }
        return """
        \(raw: access)nonisolated struct \(raw: name): PipeAddressSpace {
            \(raw: addressProperties.joined(separator: "\n"))
            \(raw: access)init() {}
        }
        """
    }

    private func frameFields(_ signal: PipeSignal) -> [String] {
        var fields = ["fileprivate var \(identifier(signal.name)): (\(signal.type))?"]
        if signal.stage.kind == .pairwise, let source = model.signals[signal.stage.source ?? ""] {
            fields.append("fileprivate var \(identifier("_history_" + signal.name)): (\(source.type))?")
        }
        return fields
    }

    private func outputs() -> DeclSyntax {
        let alphabetic = outputSignals.sorted { $0.name < $1.name }
        let fields = alphabetic.map { "\(access)let \(identifier($0.name)): \(outputType($0))" }
        let arguments = alphabetic.map { "\($0.name): frame.\(identifier($0.name))\($0.conditional ? "" : "!")" }
        let getters = alphabetic.map { signal in
            let name = identifier(signal.name)
            return """
            \(access)var \(name): \(outputType(signal)) {
                access(keyPath: \\.\(name))
                return values.\(name)
            }
            """
        }
        let notifications = outputSignals.map { signal in
            let name = identifier(signal.name)
            return """
            if previous.\(name) != next.\(name) {
                changes.append(animation: animations[\(signal.id)]) {
                    self.withMutation(keyPath: \\.\(name)) {}
                }
            }
            """
        }
        let publish = outputSignals.isEmpty ? "" : """
        let previous = values
        let next = Values(\(arguments.joined(separator: ", ")))
        guard next != previous else { return }
        values = next
        var changes = PipeOutputChanges()
        \(notifications.joined(separator: "\n"))
        changes.publish()
        """
        return """
        @MainActor @Observable
        \(raw: access)final class Outputs: PipeOutputs {
            \(raw: access)nonisolated struct Values: Equatable, Sendable {
                \(raw: fields.joined(separator: "\n"))
            }

            \(raw: getters.joined(separator: "\n"))
            @ObservationIgnored private var values: Values

            \(raw: access)init(frame: Frame) {
                values = Values(\(raw: arguments.joined(separator: ", ")))
            }

            \(raw: access)func publish(animations: [Int: PipeAnimation], frame: Frame) {
                \(raw: publish)
            }

            \(raw: access)func snapshot() -> Values {
                values
            }
        }
        """
    }

    private func outputType(_ signal: PipeSignal) -> String {
        signal.conditional ? "(\(signal.type))?" : signal.type
    }

    private func snapshots() -> (effect: DeclSyntax, pure: DeclSyntax, sample: DeclSyntax) {
        let sampleFields = levels.sorted { $0.name < $1.name }.map { signal in
            let name = identifier(signal.name)
            return "\(access)var \(name): \(signal.type) { _frame.\(name)! }"
        }
        var pureFields = signals.filter { ![.carry, .output].contains($0.stage.kind) }.map { signal in
            let name = identifier(signal.name)
            let suffix = signal.isPulse ? (signal.isVoid ? " != nil" : "") : "!"
            return (signal.name, "\(access)var \(name): \(signal.snapshotType) { _turn.frame.\(name)\(suffix) }")
        }
        pureFields += [
            ("now", "\(access)var now: ContinuousClock.Instant { _turn.now }"),
            ("sample", "\(access)var sample: SampleFrame { SampleFrame(frame: _turn.frame) }"),
        ]
        let carries = signals.filter { $0.stage.kind == .carry }.sorted { $0.name < $1.name }.map {
            "\(access)var \(identifier($0.name)): (\($0.type))? { _frame.\(identifier($0.name)) }"
        }
        let sample: DeclSyntax = """
        \(raw: access)nonisolated struct SampleFrame: Sendable {
            \(raw: sampleFields.joined(separator: "\n"))
            private let _frame: Frame

            fileprivate init(frame: Frame) { _frame = frame }
        }
        """
        let pure: DeclSyntax = """
        \(raw: access)nonisolated struct Snapshot: TurnSnapshot {
            \(raw: pureFields.sorted { $0.0 < $1.0 }.map { $0.1 }.joined(separator: "\n"))

            private let _turn: PipeTurn<Frame>

            \(raw: access)init(turn: PipeTurn<Frame>) { _turn = turn }
        }
        """
        let effect: DeclSyntax = """
        @dynamicMemberLookup
        \(raw: access)nonisolated struct EffectSnapshot: EffectTurnSnapshot {
            \(raw: carries.joined(separator: "\n"))

            private let _frame: Frame
            private let _snapshot: Snapshot

            \(raw: access)init(turn: PipeTurn<Frame>) {
                _frame = turn.frame
                _snapshot = Snapshot(turn: turn)
            }

            \(raw: access)subscript<_EffectSwiftMemberValue>(
                dynamicMember member: KeyPath<Snapshot, _EffectSwiftMemberValue>
            ) -> _EffectSwiftMemberValue {
                _snapshot[keyPath: member]
            }
        }
        """
        return (effect, pure, sample)
    }

    private func wiring() -> DeclSyntax {
        let events = signals.filter(\.isPulse).map { signal in
            "(name: \"\(signal.name)\", emitted: { $0.\(identifier(signal.name)) != nil })"
        }
        let outputNames = outputSignals.map { "\($0.id): \"\($0.name)\"" }
        let stageWiring = model.stages.filter { $0.kind.declaresSignal }.compactMap { entry($0) }
        let loopWiring = model.stages.filter { $0.kind == .loop }.compactMap { entry($0) }
        let value = """
        PipeWiring<Frame>(
            events: [\(events.joined(separator: ", "))],
            loops: \(dictionary(loopWiring)),
            outputNames: \(dictionary(outputNames)),
            stages: \(dictionary(stageWiring))
        )
        """
        if generic {
            return """
            \(raw: access)static var wiring: PipeWiring<Frame> {
                \(raw: value)
            }
            """
        }
        return "\(raw: access)static let wiring = \(raw: value)"
    }

    private func dictionary(_ entries: [String]) -> String {
        entries.isEmpty ? "[:]" : "[\(entries.joined(separator: ",\n"))]"
    }

    private func entry(_ stage: PipeStage) -> String? {
        guard let id = model.signals[stage.name]?.id else { return nil }
        if stage.kind == .delay, let source = stage.source.flatMap({ model.signals[$0] }) {
            return "\(id): [.delay(\(source.id))]"
        }
        let edges = model.reads[model.wireKey(stage), default: []].compactMap { read -> String? in
            guard let source = model.signals[read.path[0]] else { return nil }
            if read.quiet || source.stage.kind == .delay {
                return ".sample(\(source.id))"
            }
            if source.isPulse {
                return ".hear(Signals().\(identifier(source.name)))"
            }
            let path = read.path.dropFirst().map { "." + identifier($0) }.joined()
            return ".read(\(source.id), pipeField(\(keyPath(source.name)))\(path))"
        }
        return edges.isEmpty ? nil : "\(id): [\(edges.joined(separator: ", "))]"
    }

    private func identifier(_ name: String) -> String {
        "`\(name.filter { $0 != "`" })`"
    }

    private func keyPath(_ name: String) -> String {
        "\\Frame.\(identifier(name))"
    }
}
