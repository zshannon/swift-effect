import EffectSwiftMacroCore
import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import Testing

struct PipeDiagnosticTests {
    @Test(arguments: [
        (
            "conditionalCompilation",
            """
            @Pipe struct P {
                var body: some Pipeline {
                    #if DEBUG
                    Event(\\.tap)
                    #endif
                }
            }
            """
        ),
        (
            "conditionalCompilation",
            """
            @Pipe struct P {
                var body: some Pipeline { Helper }
                @PipelineBuilder var Helper: some Pipeline {
                    #if DEBUG
                    Event(\\.tap)
                    #endif
                }
            }
            """
        ),
        (
            "conditionalRead",
            #"@Pipe struct P { let mode: Int; var body: some Pipeline { switch mode { case 0: Input(\.first, Int.self, initial: 0); default: Input(\.other, Int.self, initial: 1) }; Output(\.value, Int.self) { $0.first } } }"#
        ),
        (
            "outputReadsNow",
            #"@Pipe struct P { var body: some Pipeline { Map(\.stamp, ContinuousClock.Instant.self) { $0.now } } }"#
        ),
        (
            "task",
            #"@Pipe struct P { var body: some Pipeline { Event(\.tap); Effect(on: \.tap, strategy: .merge, survives: "test") { _ in let pending = Task {}; await pending.value } } }"#
        ),
        (
            "escapingScheduler",
            #"@Pipe struct P { var body: some Pipeline { Event(\.tap); Effect(on: \.tap, strategy: .merge, survives: "test") { _ in DispatchQueue.main.asyncAfter(deadline: .now()) {} } } }"#
        ),
        ("storedVar", "@Pipe struct P { static var configuration = 1 }"),
        ("storedVar", "@Pipe struct P { lazy var configuration = 1 }"),
        (
            "inoutStage",
            #"@Pipe struct P { var body: some Pipeline { Scan(\.x, Int.self, initial: 0, survives: "test") { (state: inout Int, turn: Snapshot) in state } } }"#
        ),
        (
            "inoutStage",
            #"@Pipe struct P { var body: some Pipeline { Scan(\.x, Int.self, initial: 0, survives: "test") { state, _ in state += 1; return state } } }"#
        ),
        (
            "snapshotEscape",
            #"@Pipe struct P { var body: some Pipeline { Map(\.x, Int.self) { turn in let copy = turn; return 1 } } }"#
        ),
        (
            "snapshotEscape",
            #"@Pipe struct P { var body: some Pipeline { Map(\.x, Int.self) { turn in return turn } } }"#
        ),
        (
            "snapshotEscape",
            #"@Pipe struct P { var body: some Pipeline { Map(\.x, Int.self) { turn in call(turn) } } }"#
        ),
        (
            "snapshotEscape",
            #"@Pipe struct P { var body: some Pipeline { Map(\.x, Int.self) { turn in { turn.x }() } } }"#
        ),
        (
            "snapshotEscape",
            #"@Pipe struct P { var body: some Pipeline { Map(\.x, Int.self) { turn in { [turn] in 0 }() } } }"#
        ),
        (
            "snapshotEscape",
            #"@Pipe struct P { var body: some Pipeline { Map(\.x, Int.self) { turn in read(turn.sample) } } }"#
        ),
        (
            "missingReset",
            #"@Pipe struct P { var body: some Pipeline { Scan(\.x, Int.self, initial: 0) { state, turn in state } } }"#
        ),
        (
            "outputReadsEvent",
            #"@Pipe struct P { var body: some Pipeline { Event(\.fire); Output(\.out, Bool.self) { turn in turn.fire } } }"#
        ),
        (
            "outputReadsEvent",
            #"@Pipe struct P { var body: some Pipeline { Event(\.fire); Map(\.out, Bool.self) { turn in turn.fire } } }"#
        ),
        (
            "outputReadsNow",
            #"@Pipe struct P { var body: some Pipeline { Output(\.out, Int.self, animation: { turn in f(turn.now) }) { _ in 0 } } }"#
        ),
        (
            "carryRead",
            #"@Pipe struct P { var body: some Pipeline { Carry(\.client, Int.self); Output(\.out, Int.self) { turn in turn.client } } }"#
        ),
        (
            "invalidDelaySource",
            #"@Pipe struct P { var body: some Pipeline { Event(\.fire); Delay(\.bad, Bool.self, initial: false, of: \.fire) } }"#
        ),
        (
            "cycle",
            #"@Pipe struct P { var body: some Pipeline { Map(\.a, Int.self) { $0.b }; Map(\.b, Int.self) { $0.a } } }"#
        ),
        (
            "loopReport",
            #"@Pipe struct P { var body: some Pipeline { Input(\.input, Int.self, initial: 1); Map(\.mapped, Int.self) { $0.input }; Loop(\.input) { $0.mapped } } }"#
        ),
        (
            "conditionalRead",
            #"@Pipe struct P { var body: some Pipeline { if enabled { Input(\.a, Int.self, initial: 0) }; Delay(\.b, Int.self, initial: 0, of: \.a) }; let enabled: Bool }"#
        ),
        ("twoWriters", #"@Pipe struct P { var body: some Pipeline { Event(\.a); Event(\.a) } }"#),
        (
            "twoLoops",
            #"@Pipe struct P { var body: some Pipeline { Event(\.a); Loop(\.a) { _ in false }; Loop(\.a) { _ in true } } }"#
        ),
        (
            "sendTarget",
            #"@Pipe struct P { var body: some Pipeline { Map(\.a, Int.self) { _ in 0 }; Loop(\.a) { _ in 1 } } }"#
        ),
        (
            "noEvent",
            #"@Pipe struct P { var body: some Pipeline { Effect(on: \.missing, strategy: .merge, survives: "test") { _ in } } }"#
        ),
        (
            "inlineStageClosure",
            #"@Pipe struct P { var body: some Pipeline { Map(\.out, Int.self, Self.derive) } }"#
        ),
        (
            "inlineStageClosure",
            #"@Pipe struct P { var body: some Pipeline { Output(\.out, Int.self, animation: Self.anim) { _ in 0 } } }"#
        ),
        (
            "inlineStageClosure",
            #"@Pipe struct P { var body: some Pipeline { Scan(\.sum, Int.self, initial: 0, survives: "test", Self.fold) } }"#
        ),
        (
            "inlineStageClosure",
            #"@Pipe struct P { var body: some Pipeline { Event(\.reset); Scan(\.sum, Int.self, initial: 0, onReset: Self.reset, reset: \.reset) { state, _ in state } } }"#
        ),
        (
            "inlineStageClosure",
            #"@Pipe struct P { var body: some Pipeline { Event(\.fire, Self.fire) } }"#
        ),
        (
            "inlineStageClosure",
            #"@Pipe struct P { var body: some Pipeline { Event(\.fire); Loop(\.fire, Self.command) } }"#
        ),
        (
            "inlineStageClosure",
            #"@Pipe struct P { var body: some Pipeline { Event(\.fire); Effect(on: \.fire, strategy: .merge, survives: "test", Self.run) } }"#
        ),
        (
            "unknownSnapshotField",
            #"@Pipe struct P { var body: some Pipeline { Carry(\.client, Int.self); Map(\.out, Int.self) { turn in turn.sample._frame.client! } } }"#
        ),
        (
            "unknownSnapshotField",
            #"@Pipe struct P { var body: some Pipeline { Map(\.out, Int.self) { turn in read(turn.sample._frame) } } }"#
        ),
        (
            "delayTrigger",
            #"@Pipe struct P { var body: some Pipeline { Input(\.raw, Int.self, initial: 0); Delay(\.delayed, Int.self, initial: 0, of: \.raw); Pairwise(\.pair, of: \.delayed) } }"#
        ),
        (
            "delayTrigger",
            #"@Pipe struct P { var body: some Pipeline { Input(\.raw, Int.self, initial: 0); Delay(\.delayed, Int.self, initial: 0, of: \.raw); Effect(on: \.delayed, strategy: .merge, survives: "test") { _, _ in } } }"#
        ),
        (
            "unknownSnapshotField",
            #"@Pipe struct P { var body: some Pipeline { Map(\.out, Int.self) { turn in turn.extensionValue } } }"#
        ),
        (
            "stageStatement",
            #"@Pipe struct P { let flag: Bool; var body: some Pipeline { flag ? Input(\.a, Int.self, initial: 0) : Input(\.b, Int.self, initial: 1); Output(\.out, Int.self) { turn in turn.a } } }"#
        ),
        (
            "loopReport",
            #"@Pipe struct P { var body: some Pipeline { Input(\.a, Int.self, initial: 0); Input(\.b, Int.self, initial: 0); Loop(\.a) { $0.b + 1 }; Loop(\.b) { $0.a + 1 } } }"#
        ),
        (
            "qualifiedStage",
            #"@Pipe struct P { var body: some Pipeline { Input(\.n, Int.self, initial: 0); Map(\.x, Int.self) { $0.n }; self.Map(\.x, Int.self) { $0.n + 1 } } }"#
        ),
        (
            "qualifiedStage",
            #"@Pipe struct P { var body: some Pipeline { Input(\.n, Int.self, initial: 0); Self.Map(\.x, Int.self) { $0.n } } }"#
        ),
        (
            "reservedGenericParameter",
            #"@Pipe struct Bad<Frame: Equatable & Sendable> { var body: some Pipeline { Input(\.x, Frame.self, initial: seed) }; let seed: Frame }"#
        ),
        (
            "reservedGenericParameter",
            #"@Pipe struct Bad<Values: Equatable & Sendable> { var body: some Pipeline { Output(\.x, Values.self) { _ in seed } }; let seed: Values }"#
        ),
        ("reservedName", #"@Pipe struct P { var body: some Pipeline { Input(\.sample, Int.self, initial: 0) } }"#),
        ("reservedName", #"@Pipe struct P { var body: some Pipeline { Input(\.now, Int.self, initial: 0) } }"#),
        (
            "reservedName",
            #"@Pipe struct P { var body: some Pipeline { Input(\.n, Int.self, initial: 0); Output(\.values, Int.self) { $0.n } } }"#
        ),
        (
            "reservedType",
            #"@Pipe struct P { var body: some Pipeline { Input(\.n, Snapshot.self, initial: Snapshot()) } }"#
        ),
        (
            "nowOnlyScan",
            #"@Pipe struct P { var body: some Pipeline { Scan(\.stamp, ContinuousClock.Instant?.self, initial: nil, survives: "test") { _, turn in turn.now } } }"#
        ),
        ("notStruct", "@Pipe enum P {}"),
    ])
    func reportsExpectedDiagnostic(expected: String, source: String) throws {
        #expect(try pipeDiagnostics(source).contains(expected))
    }

    @Test
    func rejectsMoreThan256Signals() throws {
        let stages = (0 ... 256).map { "Event(\\.signal\($0))" }.joined(separator: "\n")
        let diagnostics = try pipeDiagnostics("@Pipe struct P { var body: some Pipeline { \(stages) } }")
        #expect(diagnostics == ["tooWide"])
    }
}

private func pipeDiagnostics(_ source: String) throws -> [String] {
    let file = Parser.parse(source: source)
    let declaration = try #require(file.statements.first?.item.asProtocol(DeclGroupSyntax.self))
    let attribute = try #require(declaration.attributes.first?.as(AttributeSyntax.self))
    let context = BasicMacroExpansionContext()
    _ = try PipeMacro.expansion(of: attribute, providingMembersOf: declaration, conformingTo: [], in: context)
    let known = [
        "carryRead", "conditionalCompilation", "conditionalRead", "cycle", "delayTrigger", "escapingScheduler",
        "inlineStageClosure", "inoutStage",
        "invalidDelaySource",
        "loopReport",
        "missingReset", "noEvent", "notStruct", "nowOnlyScan", "outputReadsEvent", "outputReadsNow", "qualifiedStage",
        "reservedGenericParameter", "reservedName", "reservedType", "sendTarget", "snapshotEscape", "stageStatement",
        "storedVar", "task",
        "tooWide", "twoLoops", "twoWriters", "unknownSnapshotField",
    ]
    return context.diagnostics.compactMap { diagnostic in
        known.first { diagnostic.diagnosticID == EffectDiagnosticID.named($0) }
    }
}

private enum EffectDiagnosticID {
    static func named(_ name: String) -> SwiftDiagnostics.MessageID {
        SwiftDiagnostics.MessageID(domain: "EffectSwift", id: name)
    }
}
