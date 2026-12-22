import EffectSwift
import EffectSwiftMacroCore
import MacroTesting
import Testing

@Pipe
private struct DefaultConfiguration {
    var body: some Pipeline {
        Input(\.raw, Int.self, initial: scale)
        Event(\.request)
        Effect(on: \.request, strategy: .merge, survives: "probe") { _ in _ = await Self.load() }
        if enabled {
            OptionalPart
        }
    }

    let enabled = true
    let scale = 2

    private var OptionalPart: some Pipeline {
        Output(\.result, Int.self) { turn in turn.raw }
    }

    @Effect
    private static func load() async -> Int {
        1
    }
}

@Pipe
private struct RequiredConfiguration {
    var body: some Pipeline {
        Input(\.raw, Int.self, initial: scale)
    }

    let scale: Int
}

@Pipe
public struct PublicPipeWithoutPublicInitializer {
    public var body: some Pipeline {
        Output(\.value, Int.self, animation: nil) { _ in 1 }
    }
}

@Pipe
public struct PublicPipeWithPublicInitializer {
    public var body: some Pipeline {
        Output(\.value, Int.self) { _ in 2 }
    }

    public init() {}
}

@Pipe
package struct PackagePipeWithInternalInitializer {
    package var body: some Pipeline {
        Output(\.value, Int.self) { _ in 3 }
    }

    init() {}
}

/// A generic parameter may share a name with a generic parameter of a generated member.
@Pipe
private struct Minimal<Value: Equatable & Sendable> {
    var body: some Pipeline {
        Input(\.value, Value.self, initial: seed)
        Event(\.tap)
        Output(\.current, Value.self) { turn in turn.value }
        Effect(on: \.tap, strategy: .merge, survives: "probe") { turn in
            _ = turn.value
        }
    }

    let seed: Value
}

@Suite(.macros(["Pipe": PipeMacro.self]))
@MainActor
struct PipeMacroTests {
    @Test
    func defaultInitializerAndConditionalSubpipeline() {
        let pipe = mount(DefaultConfiguration.self)
        #expect(pipe.outputs.result == 2)
        pipe.send(\.raw, 4)
        #expect(pipe.outputs.result == 4)
        let configured = PipeRuntime(RequiredConfiguration(scale: 3))
        #expect(configured.value(\.raw) == 3)
    }

    @Test
    func genericParameterNamedValueCompilesAndRuns() {
        let pipe = PipeRuntime(Minimal(seed: 1))
        #expect(pipe.outputs.current == 1)
        pipe.send(\.value, 2)
        #expect(pipe.outputs.current == 2)
    }

    @Test
    func defaultPipeWitnessHasMatchingVisibility() {
        #expect(PipeRuntime(PublicPipeWithoutPublicInitializer()).outputs.value == 1)
        #expect(mount(PublicPipeWithPublicInitializer.self).outputs.value == 2)
        #expect(PipeRuntime(PackagePipeWithInternalInitializer()).outputs.value == 3)
    }

    @Test
    func nonStructProducesAnAnchoredDiagnostic() {
        assertMacro {
            """
            @Pipe
            enum Bad {}
            """
        } diagnostics: {
            """
            @Pipe
            ┬────
            ╰─ 🛑 @Pipe requires a struct.
            enum Bad {}
            """
        }
    }

    private func mount<Root: DefaultPipe>(_ root: Root.Type) -> PipeRuntime<Root> {
        PipeRuntime(root.init())
    }
}
