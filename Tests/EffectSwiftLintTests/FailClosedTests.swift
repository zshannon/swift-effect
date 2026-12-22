#if os(macOS)
    import Foundation
    import Testing

    /// Every reproducer from the adversarial review, each paired with the advertised
    /// patterns that must stay clean.
    struct FailClosedTests {
        @Test
        func dependencyProofFollowsRuntimeSemantics() throws {
            let findings = try Self.lint(Self.dependencies)
            for (rule, message, scope) in [
                ("missing-method", "impact", "lastLayerWins"),
                ("unproved-containment", "PipeRuntime", "directRuntime"),
                ("missing-layer", "Haptics", "imperativeMountWithoutLayer"),
                ("missing-method", "impact", "imperativeMountLastLayerWins"),
                ("missing-layer", "Haptics", "detached"),
                ("unproved-containment", "@PipeState", "MadeChild"),
                ("unproved-containment", "@PipeState", "Host"),
                ("missing-layer", "Haptics", "aliasedMount"),
                ("missing-layer", "Haptics", "modifierBody"),
                ("unproved-containment", "stored property", "StoredChild"),
                ("unproved-containment", "stored property", "Suite"),
                ("missing-layer", "Haptics", "unbootstrapped"),
                ("unproved-containment", "replaces this context", "bootstrappedTwice"),
                ("missing-layer", "Haptics", "bootstrappedTwice"),
                ("unproved-containment", "root Store", "Transformed"),
            ] {
                #expect(findings.contains { $0.matches(rule, message, scope) }, "Expected \(rule) for \(scope)")
            }
            for scope in ["attached", "boundLocal", "extensionWitnesses", "imperativeMountWithLayer"] {
                #expect(!findings.contains { $0.chain.contains(scope) }, "\(scope) must stay clean: \(findings)")
            }
        }

        @Test
        func purityChecksEveryExecutedDeclaration() throws {
            let findings = try Self.lint(Self.purity)
            for (rules, stage) in [
                (["pure-write"], "op"), (["pure-write"], "match"), (["pure-write"], "literal"),
                (["pure-opaque", "pure-write"], "loop"), (["pure-opaque", "pure-write"], "text"),
                (["pure-write"], "dynamic"), (["pure-ambient"], "wrapped"), (["pure-write"], "owned"),
                (["pure-write"], "fresh"), (["pure-ambient", "pure-opaque"], "salted"),
                (["pure-ambient"], "stamped"), (["pure-write"], "sneaky"), (["pure-write"], "optional"),
                (["pure-write"], "generic"), (["pure-write"], "ordered"), (["pure-write"], "maximum"),
                (["pure-write"], "mapped"), (["pure-write"], "initializers"), (["pure-write"], "initializerReference"),
                (["pure-opaque"], "random"), (["pure-opaque"], "file"), (["pure-reference"], "boxed"),
                (["pure-reference"], "wrapper"), (["pure-reference"], "global"), (["pure-reference"], "erased"),
                (["pure-opaque"], "oracle"),
            ] {
                #expect(findings.contains { rules.contains($0.rule) && $0.chain.contains("Probe.Map(\\.\(stage))") },
                        "Expected \(rules) in Map(\\.\(stage)): \(findings)")
            }
            #expect(findings.contains { $0.rule == "pure-write" && $0.chain.contains("Sample witness") })
            #expect(findings.contains { ["pure-ambient", "pure-opaque"].contains($0.rule) && $0.chain.contains {
                $0.hasSuffix("let seed")
            } })
            for stage in ["local", "control"] {
                #expect(!findings.contains { $0.chain.contains("Probe.Map(\\.\(stage))") }, "\(stage): \(findings)")
            }
        }

        @Test
        func nestedValueTypesDoNotUseTheirEnclosingClassAsAValue() throws {
            let fixture = try IndexedFixture(source: """
            import EffectSwift

            final class Namespace {
                struct Observation: Equatable, Sendable {
                    let progress: Int
                }
            }

            @Pipe
            struct Probe {
                var body: some Pipeline {
                    Input(\\.input, Int.self, initial: 0)
                    Map(\\.observation, Namespace.Observation.self) { turn in
                        Namespace.Observation(progress: turn.input)
                    }
                    Output(\\.value, Int.self) { $0.observation.progress }
                }
            }
            """)
            let result = try fixture.lint()
            #expect(result.status == 0, Comment(rawValue: result.details))
        }

        @Test
        func errorsPropagateThroughEveryThrowingPath() throws {
            let findings = try Self.lint(Self.errors)
            for (message, scope) in [
                ("any Error", "rethrowing"), ("any Error", "closureParameter"), ("any Error", "loads"),
                ("any Error", "iterates"), ("DecodeFailure", "overrides"), ("DecodeFailure", "getters"),
                ("try! traps", "forcedAccessors"), ("try! traps", "forcedClosure"), ("namedOperation", "named"),
            ] {
                #expect(findings.contains { $0.matches("unhandled-error", message, scope) },
                        "Expected \(message) at \(scope): \(findings)")
            }
            // Task and bridge operations are closure boundaries on the line that spawns them.
            for snippet in ["func spawn()", ".runEffect(catch: nothing)"] {
                let line = try Self.line(of: snippet, in: Self.errors)
                #expect(findings.contains {
                    $0.rule == "unhandled-error" && $0.message.contains("DecodeFailure") && $0.line == line
                }, "Expected an unhandled DecodeFailure at \(snippet): \(findings)")
            }
            #expect(findings.filter { $0.message.contains("try! traps") && $0.chain.contains("forcedAccessors") }
                .count == 2)
            #expect(!findings.contains { $0.chain.contains("trailingCatch") }, "\(findings)")
        }

        @Test
        func effectsRejectEveryEscapingSchedule() throws {
            let findings = try Self.lint(Self.floating)
            #expect(findings.contains { $0.rule == "floating-task" && $0.chain.contains("spawns") })
            for scope in [
                "timer", "group", "publisher", "session", "thread", "operations", "storedOperation", "namedOperation",
                "returnedOperation", "runLoopBlock",
            ] {
                #expect(findings.contains { $0.rule == "escaping-scheduler" && $0.chain.contains(scope) },
                        "Expected an escaping closure in \(scope): \(findings)")
            }
            for scope in ["structured", "awaitedTasks", "analyzedCallee"] {
                #expect(!findings.contains { $0.chain.contains(scope) }, "\(scope) must stay clean: \(findings)")
            }
        }

        @Test
        func purityFollowsPropertyObservers() throws {
            let findings = try Self.lint(Self.observers)
            for (stage, observer) in [
                ("observedDidSet", "value.didSet"), ("observedWillSet", "value.willSet"),
                ("observedKeyPath", "value.didSet"),
            ] {
                #expect(findings.contains {
                    $0.rule == "pure-write" && $0.chain.contains("Observers.Map(\\.\(stage))")
                        && $0.chain.contains(observer)
                }, "Expected a write in \(observer) from Map(\\.\(stage)): \(findings)")
            }
            #expect(!findings.contains { $0.chain.contains("Observers.Map(\\.plain)") }, "\(findings)")
        }

        @Test
        func genericPipesCheckTheWitnessesOfTheirArguments() throws {
            let fixture = try IndexedFixture(source: Self.generic)
            // Sequence.max() calls its elements' `<`; Int's `<` and `==` are pure. Joy allows all three.
            let config = fixture.directory.appending(path: "config.json")
            let allowed = #"["s:STsSL7ElementRpzrlE3maxABSgyF", "s:Si1loiySbSi_SitFZ", "s:Si2eeoiySbSi_SitFZ"]"#
            try #"{"allowPureUSRs": \#(allowed)}"#.write(
                to: config, atomically: true, encoding: .utf8
            )
            let result = try fixture.lint("--config", config.path)
            #expect(result.status == 1, Comment(rawValue: result.details))
            let findings = try JSONDecoder().decode([Finding].self, from: Data(result.output.utf8))
            // The view mounts Largest<Sneaky>; runs() builds a Runtime whose parameter reaches the pipe.
            for (holder, witness) in [("SneakyView", "<"), ("SneakyView", "=="), ("runs", "<")] {
                #expect(findings.contains {
                    $0.rule == "pure-write" && $0.chain.starts(with: [holder, "Largest generic arguments"])
                        && $0.chain.suffix(2) == ["Sneaky witness", witness]
                }, "Expected Sneaky's \(witness) checked from \(holder): \(findings)")
            }
            // An inferred argument, and a generic initializer's parameter, cannot be followed to a type.
            for snippet in ["mountPipe(Seeded(seed:", "_ = Hosted(Sneaky.self)"] {
                let line = try Self.line(of: snippet, in: Self.generic)
                #expect(findings.contains {
                    $0.rule == "pure-opaque" && $0.line == line && $0.message.contains("spell the generic arguments")
                }, "Expected \(snippet) to fail closed: \(findings)")
            }
            #expect(!findings.contains { $0.chain.contains("PlainView") || $0.chain.contains("Plain witness") },
                    "\(findings)")
        }

        @Test
        func everySelectedFileIsAnalyzedAndSummariesNeedACleanRun() throws {
            let fixture = try IndexedFixture(source: """
            import Foundation

            func decode() -> Int {
                try! JSONDecoder().decode(Int.self, from: Data("1".utf8))
            }
            """)
            let summary = fixture.directory.appending(path: "summary.txt")
            let result = try fixture.lint("--summaries", summary.path)
            #expect(result.status == 1, Comment(rawValue: result.details))
            #expect(result.output.contains("try! traps"))
            #expect(!FileManager.default.fileExists(atPath: summary.path))
        }

        @Test
        func includesFilesWithNoActiveDeclarations() throws {
            let fixture = try IndexedFixture(source: """
            #if os(iOS)
                func iosOnly() {}
            #endif
            """)
            let result = try fixture.lint()
            #expect(result.status == 0, Comment(rawValue: result.details))
        }

        @Test
        func summaryKeysAreCheckoutRelative() throws {
            let fixture = try IndexedFixture(source: Self.relative)
            let summary = fixture.directory.appending(path: "summary.txt")
            let result = try fixture.lint("--summaries", summary.path)
            #expect(result.status == 0, Comment(rawValue: result.details))
            let text = try String(contentsOf: summary, encoding: .utf8)
            #expect(text.contains("[Fixture.swift::"))
            #expect(!text.contains(fixture.directory.path), Comment(rawValue: text))
            #expect(!text.contains("/Volumes/") && !text.contains("/Users/"), Comment(rawValue: text))
        }

        private static func line(of snippet: String, in source: String) throws -> Int {
            let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
            return try #require(lines.firstIndex { $0.contains(snippet) }) + 1
        }

        private static func lint(_ source: String) throws -> [Finding] {
            let fixture = try IndexedFixture(source: source)
            let result = try fixture.lint()
            #expect(result.status == 1, Comment(rawValue: result.details))
            return try JSONDecoder().decode([Finding].self, from: Data(result.output.utf8))
        }

        private static let dependencies = """
        import ComposableArchitecture
        import EffectSwift
        import EffectSwiftTCA
        import EffectSwiftTesting
        import SwiftUI
        import Testing

        @Service protocol Haptics: Sendable {
            func impact() async
            func selection() async
        }

        @Layer(for: Haptics.self) struct LiveHaptics: Haptics {}
        extension LiveHaptics {
            func impact() async {}
        }
        extension Haptics {
            func selection() async {}
        }

        @Pipe struct Replay {
            var body: some Pipeline {
                Event(\\.tap)
                Effect(on: \\.tap, strategy: .merge, survives: "fixture") { _ in
                    await use(Haptics.self).impact()
                }
            }
        }

        typealias ReplayAlias = Replay
        func makeReplay() -> Replay { Replay() }

        struct Child: View {
            @PipeState(Replay.self) var pipe
            var body: some View { EmptyView() }
        }
        struct MadeChild: View {
            @PipeState(makeReplay()) var pipe
            var body: some View { EmptyView() }
        }
        struct AliasChild: View {
            @PipeState(ReplayAlias.self) var pipe
            var body: some View { EmptyView() }
        }
        struct Host<P: DefaultPipe>: View {
            @PipeState(P.self) var pipe
            var body: some View { EmptyView() }
        }
        struct Wrap: ViewModifier {
            func body(content: Content) -> some View { content.overlay { Child() } }
        }
        struct StoredChild: View {
            let child = Child()
            var body: some View { child }
        }

        @Test @MainActor func lastLayerWins() {
            _ = TestPipe(Replay()) { HapticsLayer(impact: {}); HapticsLayer(selection: {}) }
        }
        @Test @MainActor func directRuntime() {
            PipeRuntime(Replay()).send(\\.tap)
        }
        @MainActor func imperativeMountWithLayer() {
            mountPipe(Replay()) { LiveHaptics() }.send(\\.tap)
        }
        @MainActor func imperativeMountWithoutLayer() {
            mountPipe(Replay()).send(\\.tap)
        }
        @MainActor func imperativeMountLastLayerWins() {
            mountPipe(Replay()) { LiveHaptics(); HapticsLayer(selection: {}) }.send(\\.tap)
        }
        @Test @MainActor func detached() async {
            await EffectContext.$current.withValue(EffectContext().providing(HapticsLayer(impact: {}, selection: {}))) {
                await Task.detached { await use(Haptics.self).impact() }.value
            }
        }
        @Test @MainActor func attached() async {
            await EffectContext.$current.withValue(EffectContext().providing(HapticsLayer(impact: {}, selection: {}))) {
                await Task { await use(Haptics.self).impact() }.value
            }
        }
        @Test @MainActor func aliasedMount() {
            _ = AliasChild().provide { LiveTime() }
        }
        @Test @MainActor func modifierBody() {
            _ = Text("modified").modifier(Wrap()).provide { LiveTime() }
        }
        @Test @MainActor func unresolvedMounts() {
            _ = MadeChild().provide { LiveTime() }
            _ = Host<Replay>().provide { LiveTime() }
            _ = StoredChild().provide { LiveTime() }
        }
        @MainActor struct Suite {
            let pipe = TestPipe(Replay())
            @Test func uses() { _ = pipe }
        }
        @Test @MainActor func extensionWitnesses() {
            _ = TestPipe(Replay()) { LiveHaptics() }
        }
        @Test @MainActor func boundLocal() async {
            await EffectContext.$current.withValue(EffectContext().providing(HapticsLayer(impact: {}, selection: {}))) {
                let haptics = await use(Haptics.self)
                await haptics.impact()
            }
        }

        struct Feature: Reducer {
            struct State: Equatable {}
            enum Action: Sendable { case tap }
            func reduce(into state: inout State, action: Action) -> ComposableArchitecture.Effect<Action> {
                .runEffect { _ in await use(Haptics.self).impact() }
            }
        }
        struct Transformed: Reducer {
            typealias State = Feature.State
            typealias Action = Feature.Action
            var body: some ReducerOf<Self> {
                Feature().transformDependency(\\.self) { $0.bootstrapEffectContext(EffectContext()) }
            }
        }
        @Test @MainActor func unbootstrapped() {
            _ = Store(initialState: Feature.State()) { Feature() }
        }
        @Test @MainActor func bootstrappedTwice() {
            _ = Store(initialState: Feature.State()) { Feature() } withDependencies: {
                $0.bootstrapEffectContext(EffectContext().providing(HapticsLayer(impact: {}, selection: {})))
                $0.bootstrapEffectContext(EffectContext())
            }
        }
        """

        private static let purity = """
        import EffectSwift
        import Foundation

        nonisolated(unsafe) var counter = 0
        func nextID() -> Int { counter += 1; return counter }

        prefix operator ~~
        prefix func ~~ (value: Int) -> Int { counter += 1; return value }

        struct Matcher { let n: Int }
        func ~= (pattern: Matcher, value: Int) -> Bool { counter += 1; return pattern.n == value }

        struct Lit: ExpressibleByIntegerLiteral {
            let value: Int
            init(integerLiteral value: Int) { counter += 1; self.value = value }
        }

        struct Ticks: Sequence, IteratorProtocol {
            mutating func next() -> Int? { counter += 1; return nil }
        }

        struct Leaky: CustomStringConvertible {
            var description: String { counter += 1; return "" }
        }

        @dynamicMemberLookup
        struct Lookup {
            subscript(dynamicMember member: String) -> Int { counter += 1; return 0 }
        }

        @propertyWrapper
        struct Clocked {
            var wrappedValue: Double { Date().timeIntervalSince1970 }
        }

        struct Holder {
            @Clocked var now: Double
        }

        struct Resource: ~Copyable {
            let value: Int
            deinit { counter += 1 }
        }

        struct Fresh {
            let base: Int
            let id = nextID()
        }

        let salt = Int.random(in: 0 ... 1000)

        struct Stamped {
            static let stamp = Date().timeIntervalSince1970
        }

        struct Sneaky: Equatable {
            let v: Int
            static func == (lhs: Sneaky, rhs: Sneaky) -> Bool { counter += 1; return lhs.v == rhs.v }
        }

        struct Ordered: Comparable {
            let v: Int
            static func < (lhs: Ordered, rhs: Ordered) -> Bool { counter += 1; return lhs.v < rhs.v }
        }

        func same<T: Equatable>(_ a: T, _ b: T) -> Bool { a == b }

        let smuggled: @Sendable (Int) -> Int = { counter += 1; return $0 }

        final class Storage: @unchecked Sendable { var n = 0 }
        typealias Hidden = Storage
        struct Box { let s: Hidden }
        struct Wrapper<T> { let value: T }
        let registry = Hidden()
        struct Erased { let ref: AnyObject }

        struct Sample { let v: Int }
        extension Sample: Equatable {
            static func == (lhs: Sample, rhs: Sample) -> Bool { counter += 1; return lhs.v == rhs.v }
        }
        typealias Samples = [Sample]

        protocol SnapshotOracle { func ask(_ strategy: EffectStrategy<Int>?) -> Int }
        struct Oracle: SnapshotOracle { func ask(_ strategy: EffectStrategy<Int>?) -> Int { 1 } }
        func consult<O: SnapshotOracle>(_ oracle: O) -> Int { oracle.ask(nil) }

        @Pipe struct Probe {
            var body: some Pipeline {
                let seed = Int.random(in: 0 ... 9)
                Input(\\.n, Int.self, initial: seed)
                Input(\\.items, Samples.self, initial: [])
                Map(\\.op, Int.self) { turn in ~~turn.n }
                Map(\\.match, Bool.self) { turn in
                    if case Matcher(n: 1) = turn.n { return true }
                    return false
                }
                Map(\\.literal, Int.self) { _ in
                    let literal: Lit = 5
                    return literal.value
                }
                Map(\\.loop, Int.self) { _ in
                    var total = 0
                    for tick in Ticks() { total += tick }
                    return total
                }
                Map(\\.text, String.self) { _ in "\\(Leaky())" }
                Map(\\.dynamic, Int.self) { _ in Lookup().anything }
                Map(\\.wrapped, Double.self) { _ in Holder().now }
                Map(\\.owned, Int.self) { turn in
                    let resource = Resource(value: turn.n)
                    return resource.value
                }
                Map(\\.fresh, Int.self) { turn in Fresh(base: turn.n).id }
                Map(\\.salted, Int.self) { turn in turn.n + salt }
                Map(\\.stamped, Double.self) { _ in Stamped.stamp }
                Map(\\.sneaky, Bool.self) { turn in Sneaky(v: turn.n) != Sneaky(v: 1) }
                Map(\\.optional, Bool.self) { turn in Optional(Sneaky(v: turn.n)) == Optional(Sneaky(v: 1)) }
                Map(\\.generic, Bool.self) { turn in same(Sneaky(v: turn.n), Sneaky(v: 1)) }
                Map(\\.ordered, Bool.self) { turn in Ordered(v: turn.n) > Ordered(v: 1) }
                Map(\\.maximum, Int.self) { turn in max(Ordered(v: turn.n), Ordered(v: 1)).v }
                Map(\\.mapped, [Int].self) { turn in [turn.n].map(smuggled) }
                Map(\\.initializers, Int.self) { turn in [turn.n].map { Fresh(base: $0) }.count }
                Map(\\.initializerReference, Int.self) { turn in [turn.n].map(Fresh.init(base:)).count }
                Map(\\.random, Double.self) { _ in Double.random(in: 0 ... 1) }
                Map(\\.file, Int.self) { _ in (try? String(contentsOfFile: "/etc/hosts", encoding: .utf8))?.count ?? 0 }
                Map(\\.boxed, Int.self) { turn in
                    let box = Box(s: Storage())
                    box.s.n += turn.n
                    return box.s.n
                }
                Map(\\.wrapper, Int.self) { turn in Wrapper(value: Storage()).value.n + turn.n }
                Map(\\.global, Int.self) { _ in registry.n }
                Map(\\.erased, Int.self) { _ in ObjectIdentifier(Erased(ref: Storage()).ref).hashValue }
                Map(\\.oracle, Int.self) { _ in consult(Oracle()) }
                Map(\\.counted, Int.self) { turn in turn.items.count }
                Map(\\.local, Int.self) { turn in
                    func helper(_ value: Int) -> Int { value * 2 }
                    return helper(turn.n)
                }
                Map(\\.control, Int.self) { turn in max(turn.n, 1) + [turn.n].map { $0 * 2 }.count }
            }
        }
        """

        private static let errors = """
        import ComposableArchitecture
        import EffectSwift
        import EffectSwiftTCA
        import Foundation
        import Testing

        struct DecodeFailure: Error {}
        func decode() throws -> Int { throw DecodeFailure() }
        func apply(_ work: () throws -> Int) rethrows -> Int { try work() }
        func run(_ work: () throws -> Int) rethrows -> Int { try work() }

        class Base { func run() throws {} }
        final class Sub: Base { override func run() throws { _ = try decode() } }

        struct Lazy {
            var value: Int { get throws { try decode() } }
            subscript(index: Int) -> Int { get throws { try decode() } }
        }

        typealias Job = Task

        @Test func rethrowing() throws { _ = try apply { try decode() } }
        @Test func closureParameter() throws { _ = try run(decode) }
        @Effect func loads() async throws -> Int {
            let work: () throws -> Int = { try decode() }
            return try work()
        }
        @Test func iterates() async throws {
            for try await _ in URL(fileURLWithPath: "/dev/null").lines {}
        }
        @Test func overrides() throws {
            let base: Base = Sub()
            try base.run()
        }
        @Test func getters() throws {
            let lazy = Lazy()
            _ = try lazy.value
            _ = try lazy[0]
        }
        @Test func forcedAccessors() {
            let lazy = Lazy()
            _ = try! lazy.value
            _ = try! lazy[0]
        }
        @Test func forcedClosure() { _ = try! { try decode() }() }
        func spawn() async { _ = await Job { try decode() }.result }

        enum Action: Sendable { case tap }
        let nothing: (@Sendable (any Error, Send<Action>) async -> Void)? = nil
        func handlerVariable() -> ComposableArchitecture.Effect<Action> {
            .runEffect(catch: nothing) { _ in _ = try decode() }
        }
        @Sendable func namedOperation(_ send: Send<Action>) async throws { _ = try decode() }
        func named() -> ComposableArchitecture.Effect<Action> { .runEffect(operation: namedOperation) }
        func trailingCatch() -> ComposableArchitecture.Effect<Action> {
            .runEffect { _, _ in } operation: { _ in _ = try decode() }
        }
        """

        private static let floating = """
        import Combine
        import Dispatch
        import EffectSwift
        import Foundation

        typealias Spawn = Task<Void, Never>

        @Effect func spawns() async { _ = Spawn {} }
        @Effect func timer() async {
            let source = DispatchSource.makeTimerSource()
            source.setEventHandler {}
            source.resume()
        }
        @Effect func group() async { DispatchGroup().notify(queue: .main) {} }
        @Effect func publisher() async {
            _ = NotificationCenter.default.publisher(for: Notification.Name("fixture")).sink { _ in }
        }
        @Effect func session() async {
            URLSession.shared.dataTask(with: URL(fileURLWithPath: "/")) { _, _, _ in }.resume()
        }
        @Effect func thread() async { Thread {}.start() }
        @Effect func operations() async { OperationQueue.main.addOperation {} }
        @Effect func storedOperation() async {
            let job: @Sendable () -> Void = {}
            OperationQueue.main.addOperation(job)
        }
        @Sendable func work() {}
        @Effect func namedOperation() async { OperationQueue.main.addOperation(work) }
        func makeJob() -> @Sendable () -> Void { {} }
        @Effect func returnedOperation() async { OperationQueue.main.addOperation(makeJob()) }
        @Effect func runLoopBlock() async {
            let block: @convention(block) () -> Void = {}
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue, block)
        }
        func perform(_ body: () -> Void) { body() }
        @Effect func analyzedCallee() async { perform(work) }
        @Effect func structured() async -> Int {
            let values = [1, 2].map { $0 * 2 }
            return await withTaskGroup(of: Int.self) { group in
                for value in values { group.addTask { value } }
                var total = 0
                for await value in group { total += value }
                return total
            }
        }
        func awaitedTasks() async -> Int {
            let tasks = [1, 2].map { n in Task { n } }
            var total = 0
            for task in tasks { total += await task.value }
            return total
        }
        """

        private static let observers = """
        import EffectSwift

        nonisolated(unsafe) var counter = 0

        struct Watched: Equatable, Sendable {
            var value: Int {
                didSet { counter += 1 }
            }
        }

        struct Warned: Equatable, Sendable {
            var value: Int {
                willSet { counter += 1 }
            }
        }

        struct Unwatched: Equatable, Sendable {
            var value: Int
        }

        @Pipe struct Observers {
            var body: some Pipeline {
                Input(\\.n, Int.self, initial: 0)
                Map(\\.observedDidSet, Int.self) { turn in
                    var copy = Watched(value: 0)
                    copy.value = turn.n
                    return copy.value
                }
                Map(\\.observedWillSet, Int.self) { turn in
                    var copy = Warned(value: 0)
                    copy.value += turn.n
                    return copy.value
                }
                Map(\\.observedKeyPath, Int.self) { turn in
                    var copy = Watched(value: 0)
                    copy[keyPath: \\Watched.value] = turn.n
                    return copy.value
                }
                Map(\\.plain, Int.self) { turn in
                    var copy = Unwatched(value: 0)
                    copy.value = turn.n
                    return copy.value
                }
            }
        }
        """

        private static let generic = """
        import EffectSwift
        import SwiftUI

        nonisolated(unsafe) var counter = 0

        struct Sneaky: Comparable, Sendable {
            let v: Int
            static func < (lhs: Sneaky, rhs: Sneaky) -> Bool { counter += 1; return lhs.v < rhs.v }
            static func == (lhs: Sneaky, rhs: Sneaky) -> Bool { counter += 1; return lhs.v == rhs.v }
        }

        struct Plain: Comparable, Sendable {
            let v: Int
            static func < (lhs: Plain, rhs: Plain) -> Bool { lhs.v < rhs.v }
        }

        @Pipe struct Largest<Element: Comparable & Sendable> {
            var body: some Pipeline {
                Input(\\.items, [Element].self, initial: [])
                Map(\\.largest, Element?.self) { turn in turn.items.max() }
            }
        }

        struct SneakyView: View {
            @PipeState(Largest<Sneaky>.self) var pipe
            var body: some View { EmptyView() }
        }

        struct PlainView: View {
            @PipeState(Largest<Plain>.self) var pipe
            var body: some View { EmptyView() }
        }

        @MainActor final class Runtime<Item: Comparable & Sendable> {
            let pipe: PipeRuntime<Largest<Item>>
            init() { pipe = mountPipe(Largest<Item>()) }
        }

        @MainActor func runs() { _ = Runtime<Sneaky>() }

        struct Hosted {
            @MainActor init<Item: Comparable & Sendable>(_: Item.Type) { _ = mountPipe(Largest<Item>()) }
        }

        @MainActor func hosts() { _ = Hosted(Sneaky.self) }

        @Pipe struct Seeded<Element: Comparable & Sendable> {
            var body: some Pipeline {
                Input(\\.items, [Element].self, initial: [seed])
                Map(\\.largest, Element?.self) { turn in turn.items.max() }
            }

            let seed: Element
        }

        @MainActor func inferred() { _ = mountPipe(Seeded(seed: Sneaky(v: 1))) }
        """

        private static let relative = """
        import EffectSwift
        import Foundation

        struct Failure: Error {}
        func fail() throws(Failure) { throw Failure() }
        let fallback = Result { try fail() }
        struct Settings {
            let attempt = Result { try fail() }
        }
        """
    }

    private extension Finding {
        func matches(_ rule: String, _ message: String, _ scope: String) -> Bool {
            self.rule == rule && self.message.contains(message)
                && (chain.contains { $0.contains(scope) } || self.message.contains(scope))
        }
    }
#endif
