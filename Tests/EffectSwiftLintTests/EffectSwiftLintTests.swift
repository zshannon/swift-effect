#if os(macOS)
    @testable import EffectSwiftLintCore
    import Foundation
    import Testing

    struct EffectSwiftLintTests {
        @Test
        func cleanAnalysisAndExactSummaryVerification() throws {
            let fixture = try IndexedFixture(source: Self.positive)
            let summary = fixture.directory.appending(path: "summary.txt")
            let written = try fixture.lint("--summaries", summary.path)
            #expect(written.status == 0, Comment(rawValue: written.details))
            #expect(written.output == "[]\n")
            let text = try String(contentsOf: summary, encoding: .utf8)
            #expect(text.contains("R=Haptics"))
            #expect(text.contains("E=FirstFailure | SecondFailure"))
            #expect(text.contains("pipe Replay"))
            let verified = try fixture.lint("--verify-summaries", summary.path)
            #expect(verified.status == 0, Comment(rawValue: verified.details))

            try (text + "removed symbol\n").write(to: summary, atomically: true, encoding: .utf8)
            let drift = try fixture.lint("--verify-summaries", summary.path)
            #expect(drift.status == 1)
            #expect(drift.errors.contains("summary drift"))
            #expect(drift.errors.contains("- removed symbol"))
        }

        @Test
        func findingsIdentifyTheWrittenLocationAndCallChain() throws {
            let fixture = try IndexedFixture(source: Self.negative)
            let result = try fixture.lint()
            #expect(result.status == 1, Comment(rawValue: result.details))
            let diagnostics = try JSONDecoder().decode([Finding].self, from: Data(result.output.utf8))
            for expected in [
                ("missing-layer", "await use(Storage.self)", 19, "BadPipe.Effect"),
                ("missing-method", "await use(Haptics.self)", 19, "BadPipe.Effect"),
                ("unproved-containment", "AnyView(", 9, "unprovedView"),
                ("unproved-containment", "UIHostingController(", 9, "unprovedUIKit"),
                ("unhandled-error", "@Test func raises()", 1, "throwsTyped"),
                ("unhandled-error", "@Effect func opaque()", 1, "decode"),
                ("pure-ambient", "Date()", 9, "badSeed"),
                ("pure-write", "shared += 1", 5, "increment"),
                ("pure-ambient", "print(value)", 9, "computed"),
                ("pure-ambient", "print(lhs.value)", 9, "=="),
                ("pure-reference", "captured.value", 60, "Output"),
                ("floating-task", "Task { 42 }", 9, "discards"),
                ("floating-task", "detached { 42 }", 18, "discards"),
                ("missing-layer", "turn.now == turn.now", 22, "use(Time.self)"),
                ("floating-effect", "operation as", 9, "discards"),
                ("snapshotEscape", "return turn", 12, "escape"),
            ] {
                let lines = Self.negative.split(separator: "\n", omittingEmptySubsequences: false)
                let line = try #require(lines.firstIndex { $0.contains(expected.1) })
                let match = diagnostics.filter { $0.line == line + 1 && $0.rule == expected.0 }
                #expect(match.contains { finding in
                    finding.file == fixture.source.path && finding.column == expected.2 &&
                        (finding.chain.contains { $0.contains(expected.3) } || finding.message.contains(expected.3))
                }, "Expected \(expected) in \(result.details)")
            }
        }

        @Test
        func receiptsKeepPerModuleDeploymentVersionsAndRejectConflictingTargets() throws {
            func file(_ module: String, _ target: String) -> IndexedFile {
                IndexedFile(module: module, occurrences: [], path: "", record: "", target: target, unit: "")
            }
            let joy = file("Joy", "arm64-apple-macosx15.0")
            let editor = file("Editor", "arm64-apple-macosx26.0")
            let identity = try FreshnessReceipt.targetIdentity([joy, editor])
            #expect(identity == "Editor=arm64-apple-macosx26.0,Joy=arm64-apple-macosx15.0")
            #expect(try FreshnessReceipt.targetIdentity([editor, joy]) == identity)
            for conflict in [
                file("Joy", editor.target),
                file("Editor", "arm64-apple-ios26.0-simulator"),
                file("Editor", "x86_64-apple-macosx26.0"),
                file("Editor", ""),
            ] {
                #expect(throws: StaleIndexError.self) {
                    try FreshnessReceipt.targetIdentity([joy, conflict])
                }
            }
        }

        @Test
        func rejectsStaleAndIncompleteIndexesAndReceipts() throws {
            let fixture = try IndexedFixture(source: Self.positive)
            let extra = fixture.source.deletingLastPathComponent().appending(path: "Missing.swift")
            try "struct Missing {}".write(to: extra, atomically: true, encoding: .utf8)
            let incomplete = try fixture.lint()
            #expect(incomplete.status == 3)
            #expect(incomplete.errors.contains("Missing.swift"))
            try FileManager.default.removeItem(at: extra)

            let modification = try fixture.source.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            try (Self.positive + "\n// Source changed after index production.\n").write(
                to: fixture.source,
                atomically: true,
                encoding: .utf8
            )
            if let modification {
                try FileManager.default.setAttributes(
                    [.modificationDate: modification],
                    ofItemAtPath: fixture.source.path
                )
            }
            let stale = try fixture.lint()
            #expect(stale.status == 3)
            #expect(stale.errors.contains("stale freshness receipt"))

            // Only a stale index or receipt asks the runner to rebuild the lanes.
            let missing = try fixture.lint("--receipt", extra.path, useReceipt: false)
            #expect(missing.status == 2)
            let batch = try fixture.lintBatch([[], ["--format", "invalid"]])
            #expect(batch.status == 2, Comment(rawValue: batch.details))
            #expect(batch.errors.contains("stale freshness receipt"))
            #expect(batch.errors.contains("expected --format"))
            let invalid = try fixture.lint("--receipt-mode", "rebuild")
            #expect(invalid.status == 2, Comment(rawValue: invalid.details))
        }

        @Test
        func sealedUnitSelectionMatchesFullScanAndRejectsIndexChanges() throws {
            let fixture = try IndexedFixture(source: Self.negative)
            let filtered = try fixture.lint()
            let complete = try fixture.lint(useReceipt: false)
            #expect(filtered.status == 1, Comment(rawValue: filtered.details))
            #expect(filtered.status == complete.status)
            #expect(filtered.output == complete.output)

            let manager = FileManager.default
            let units = fixture.directory.appending(path: "index/v5/units")
            let names = try manager.contentsOfDirectory(atPath: units.path)
            let name = try #require(names.first(where: { $0.hasPrefix("Fixture.o-") }))
            let unit = units.appending(path: name)
            let duplicate = units.appending(path: "Other.o-conflicting")
            try manager.copyItem(at: unit, to: duplicate)
            let conflict = try fixture.lint()
            #expect(conflict.status == 3)
            #expect(conflict.errors.contains("unit inventory changed"))
            let fullConflict = try fixture.lint(useReceipt: false)
            #expect(fullConflict.status == 3)
            #expect(fullConflict.errors.contains("conflicting records"))
            try manager.removeItem(at: duplicate)

            let records = fixture.directory.appending(path: "index/v5/records")
            let files = try #require(manager.enumerator(at: records, includingPropertiesForKeys: nil))
            let record = try #require(files.compactMap { $0 as? URL }.first {
                $0.lastPathComponent.hasPrefix("Fixture.swift-")
            })
            try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: record.path)
            let backdated = try fixture.lint()
            #expect(backdated.status == 3)
            #expect(backdated.errors.contains("record identities changed"))
        }

        @Test
        func summaryVerificationRequiresASealedReceipt() throws {
            let fixture = try IndexedFixture(source: Self.positive)
            let summary = fixture.directory.appending(path: "summary.txt")
            let missing = try fixture.lint("--verify-summaries", summary.path, useReceipt: false)
            #expect(missing.status == 2)
            #expect(missing.errors.contains("--verify-summaries requires a sealed --receipt"))
            try fixture.lint(mode: "capture").check()
            let pending = fixture.receipt.path + ".pending"
            let unsealed = try fixture.lint("--verify-summaries", summary.path, "--receipt", pending, useReceipt: false)
            #expect(unsealed.status == 3, Comment(rawValue: unsealed.details))
        }

        @Test
        func preexistingIndexCannotSealANewBuildReceipt() throws {
            let fixture = try IndexedFixture(source: Self.positive)
            try fixture.lint(mode: "capture").check()
            // The source predates its matching index. Only the new build boundary
            // can reject the old units in this test.
            let paths = try FileManager.default.contentsOfDirectory(
                at: fixture.directory.appending(path: "index/v5/units"),
                includingPropertiesForKeys: nil
            )
            try #require(!paths.isEmpty)
            let oldDate = Date(timeIntervalSince1970: 1)
            try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: fixture.source.path)
            for path in paths {
                try FileManager.default.setAttributes(
                    [.modificationDate: oldDate.addingTimeInterval(1)], ofItemAtPath: path.path
                )
            }
            let stale = try fixture.lint(mode: "seal")
            #expect(stale.status == 3)
            #expect(stale.errors.contains("stale index unit"))
        }

        @Test
        func failsClosedAtWitnessGetterAndClosureBoundaries() throws {
            let fixture = try IndexedFixture(dependency: Self.opaqueRoutes, source: Self.boundaries)
            let result = try fixture.lint()
            #expect(result.status == 1, Comment(rawValue: result.details))
            let diagnostics = try JSONDecoder().decode([Finding].self, from: Data(result.output.utf8))
            for (rule, message, scope) in [
                ("missing-method", "now", "missingClock"),
                ("missing-method", "now", "missingClockFromProvide"),
                ("missing-method", "ping", "optionalLocal"),
                ("missing-method", "ping", "optionalParameter"),
                ("pure-opaque", "systemUptime", "Boundaries.Map"),
                ("pure-ambient", "print", "=="),
                ("unhandled-error", "any Error", "closure"),
                ("floating-task", "Task", "Boundaries.Effect"),
                ("unproved-containment", "Bridge", "representableRoute"),
                ("unproved-containment", "opaqueFactory", "opaqueRoute"),
                ("unproved-containment", "erasedFactory", "erasedRoute"),
            ] {
                #expect(diagnostics.contains {
                    $0.rule == rule && $0.message.contains(message) &&
                        ($0.chain.contains { $0.contains(scope) } || $0.message.contains(scope))
                }, "Expected \(rule) for \(scope): \(result.details)")
            }
            #expect(!diagnostics.contains { $0.chain.contains("knownWitnesses") })
            #expect(!diagnostics
                .contains { $0.rule == "pure-ambient" && $0.chain.contains { $0.contains("Boundaries.Scan") } })
            #expect(diagnostics
                .contains {
                    $0.rule == "pure-ambient" && $0.message.contains("now") && $0.chain
                        .contains { $0.contains("Boundaries.Map") }
                })
        }

        @Test
        func multiplePackageRootsCheckPilotStagesAndProvision() throws {
            let fixture = try IndexedFixture(joyTest: Self.pilotNegative, source: Self.positive)
            let result = try fixture.lint()
            #expect(result.status == 1, Comment(rawValue: result.details))
            let diagnostics = try JSONDecoder().decode([Finding].self, from: Data(result.output.utf8))
            #expect(diagnostics.contains {
                $0.file.hasSuffix("/Tests/JoyTests/Pilot.swift") && $0.rule == "missing-layer"
                    && $0.message.contains("PilotHaptics")
            })
            #expect(diagnostics.contains {
                $0.file.hasSuffix("/Tests/JoyTests/Pilot.swift") && $0.rule == "missing-method"
                    && $0.message.contains("selection")
            })
            #expect(diagnostics.contains {
                $0.file.hasSuffix("/Tests/JoyTests/Pilot.swift") && $0.rule == "pure-ambient"
                    && $0.chain.contains { $0.contains("Pilot.Map") }
            })
            #expect(diagnostics.contains {
                $0.file.hasSuffix("/Tests/JoyTests/Pilot.swift") && $0.rule == "pure-ambient"
                    && $0.chain.contains { $0.contains("Pilot.Scan") }
            })
        }

        @Test
        func checksIndirectEffectsAndExternalPurity() throws {
            let fixture = try IndexedFixture(
                dependency: "nonisolated(unsafe) public var externalFlag = 1",
                source: Self.reviewRegressions
            )
            let result = try fixture.lint()
            #expect(result.status == 1, Comment(rawValue: result.details))
            let diagnostics = try JSONDecoder().decode([Finding].self, from: Data(result.output.utf8))
            for (rule, name) in [
                ("pure-opaque", "compute"), ("pure-opaque", "externalFlag"),
                ("escaping-scheduler", "asyncAfter"), ("escaping-scheduler", "scheduledTimer"),
                ("escaping-scheduler", "addObserver"), ("floating-task", "unstructured Task inside Effect"),
                ("unhandled-error", "ComputeError"), ("unhandled-error", "try!"),
                ("unproved-containment", "provide service layers"),
            ] {
                #expect(diagnostics.contains { $0.rule == rule && $0.message.contains(name) },
                        "Expected \(rule) for \(name): \(result.details)")
            }
            #expect(diagnostics.filter { $0.message.contains("provide service layers") }.count == 1)
        }

        @Test
        func simulatorIndexChecksIOSOnlyHostingController() throws {
            let fixture = try IndexedFixture(simulator: true, source: """
            import SwiftUI
            import Testing

            @Test @MainActor func platformBridge() {
                #if os(iOS)
                _ = UIHostingController(rootView: Text("iOS only"))
                #endif
            }
            """)
            let result = try fixture.lint()
            #expect(result.status == 1, Comment(rawValue: result.details))
            #expect(result.output.contains("unproved-containment"))
            #expect(result.output.contains("UIHostingController"))
        }

        @Test
        func incrementalCaptureRejectsTamperedUnit() throws {
            let fixture = try IndexedFixture(source: Self.positive)
            let units = try FileManager.default.contentsOfDirectory(
                at: fixture.directory.appending(path: "index/v5/units"), includingPropertiesForKeys: nil
            )
            let unit = try #require(units.first { $0.lastPathComponent.hasPrefix("Fixture.o-") })
            let unitDate = try #require(unit.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate)
            try FileManager.default.setAttributes(
                [.modificationDate: unitDate.addingTimeInterval(10)], ofItemAtPath: unit.path
            )
            let tampered = try fixture.lint()
            #expect(tampered.status == 3)
            #expect(tampered.errors.contains("record identities changed"))
            let capture = try fixture.lint(mode: "capture")
            #expect(capture.status == 3)
            #expect(capture.errors.contains("record identities changed"))
        }

        @Test
        func unchangedIncrementalUnitsCanResealButBackdatedEditsCannot() throws {
            let fixture = try IndexedFixture(source: Self.positive)
            try fixture.lint(mode: "capture").check()
            try fixture.lint(mode: "seal").check()

            let modification = try #require(fixture.source.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate)
            try (Self.positive + "\n// Changed without changing mtime\n").write(
                to: fixture.source, atomically: true, encoding: .utf8
            )
            try FileManager.default.setAttributes([.modificationDate: modification], ofItemAtPath: fixture.source.path)
            try fixture.lint(mode: "capture").check()
            let stale = try fixture.lint(mode: "seal")
            #expect(stale.status == 3)
            #expect(stale.errors.contains("stale index unit"))
        }

        @Test
        func semanticSummaryKeysSurviveLineShifts() throws {
            let first = try IndexedFixture(source: Self.positive)
            let second = try IndexedFixture(source: "\n// Add a header.\n" + Self.positive)
            let summary = first.directory.appending(path: "summary.txt")
            try first.lint("--summaries", summary.path).check()
            let result = try second.lint("--verify-summaries", summary.path)
            #expect(result.status == 0, Comment(rawValue: result.details))
        }

        private static let boundaries = """
        import AppKit
        import ComposableArchitecture
        import EffectSwift
        import EffectSwiftTCA
        import EffectSwiftTesting
        import Foundation
        import RouteDependency
        import SwiftUI
        import Testing

        @Service protocol Pinger: Sendable { func ping() async }

        struct InputEquality: Equatable, Sendable {
            let value: Int
            static func == (lhs: Self, rhs: Self) -> Bool {
                print(lhs.value)
                return lhs.value == rhs.value
            }
        }

        @Pipe struct Boundaries {
            var body: some Pipeline {
                Input(\\.value, InputEquality.self, initial: InputEquality(value: 0))
                Event(\\.tap)
                Map(\\.ambient, ContinuousClock.Instant.self) { _ in ContinuousClock.now }
                Map(\\.uptime, Double.self) { _ in ProcessInfo.processInfo.systemUptime }
                Scan(\\.seen, Bool.self, initial: false, survives: "test") { _, turn in
                    turn.tap && turn.now == turn.now
                }
                Effect(on: \\.tap, strategy: .merge, survives: "test") { _ in
                    escapedTask()
                }
                Effect(on: \\.tap, strategy: .merge, survives: "service") { _ in
                    await use(Pinger.self).ping()
                }
            }
        }

        func escapedTask() { Task { 1 } }
        func pingImplementation() async {}
        let pingValue: @Sendable () async -> Void = {}

        @Test @MainActor func knownWitnesses() {
            _ = TestPipe(Boundaries()) { PingerLayer(ping: pingImplementation); TimeLayer(now: { .now }) }
            _ = TestPipe(Boundaries()) { PingerLayer(ping: pingValue); LiveTime() }
        }

        @Test @MainActor func optionalLocal() {
            let ping: (@Sendable () async -> Void)? = nil
            _ = TestPipe(Boundaries()) { PingerLayer(ping: ping); LiveTime() }
        }

        @MainActor func optionalParameter(_ ping: (@Sendable () async -> Void)?) {
            _ = TestPipe(Boundaries()) { PingerLayer(ping: ping); LiveTime() }
        }

        @Test @MainActor func callsOptionalParameter() { optionalParameter(nil) }

        @Test @MainActor func missingClock() {
            _ = TestPipe(Boundaries()) { PingerLayer(ping: {}); TimeLayer(sleep: { _ in }) }
        }

        struct TimedView: View {
            @PipeState(Boundaries.self) var pipe
            var body: some View { EmptyView() }
        }

        @Test @MainActor func missingClockFromProvide() {
            _ = TimedView().provide {
                PingerLayer(ping: {})
                TimeLayer(sleep: { _ in })
            }
        }

        func missingTCAHandler() -> ComposableArchitecture.Effect<Int> {
            .runEffect { _ in
                _ = try JSONDecoder().decode(Int.self, from: Data())
            }
        }

        func caughtTCAError() -> ComposableArchitecture.Effect<Int> {
            .runEffect(catch: { _, _ in }) { _ in
                _ = try JSONDecoder().decode(Int.self, from: Data())
            }
        }

        struct Bridge {
            func makeNSView(context: Context) -> NSView { NSView() }
            func updateNSView(_ nsView: NSView, context: Context) {}
        }
        extension Bridge: NSViewRepresentable {}

        @MainActor func erasedFactory() -> AnyView { AnyView(Bridge()) }
        @Test @MainActor func representableRoute() { _ = Bridge() }
        @Test @MainActor func erasedRoute() { _ = erasedFactory() }
        @Test @MainActor func opaqueRoute() { _ = opaqueFactory() }
        """

        private static let negative = """
        import EffectSwift
        import EffectSwiftTesting
        import Foundation
        import SwiftUI
        import Testing
        #if canImport(UIKit)
        import UIKit
        #else
        typealias UIHostingController<Content: View> = NSHostingController<Content>
        #endif

        @Service protocol Haptics: Sendable {
            func impact() async
            func selection() async
        }
        @Service protocol Storage: Sendable { func load() async }
        nonisolated(unsafe) var shared = 0
        func increment() -> Int {
            shared += 1
            return shared
        }
        func badSeed() -> Int {
            Int(Date().timeIntervalSince1970)
        }
        struct Item: Equatable, Sendable {
            static func == (lhs: Self, rhs: Self) -> Bool {
                print(lhs.value)
                return lhs.value == rhs.value
            }
            var computed: Int {
                print(value)
                return value
            }
            let value: Int
        }
        final class Reference: Sendable {
            let value = 2
        }
        @Pipe struct BadPipe {
            var body: some Pipeline {
                Input(\\.number, Int.self, initial: badSeed())
                Event(\\.tap)
                Output(\\.first, Int.self) { turn in turn.number + increment() }
                Output(\\.second, Int.self) { turn in turn.number + captured.value }
                Output(\\.third, Item.self) { turn in Item(value: turn.number) }
                Output(\\.fourth, Int.self) { turn in Item(value: turn.number).computed }
                Effect(on: \\.tap, strategy: .merge, survives: "fixture") { turn in
                    _ = turn.now == turn.now
                    await use(Storage.self).load()
                    await use(Haptics.self).selection()
                }
            }
            let captured = Reference()
        }
        struct Child: View {
            @PipeState(BadPipe.self) var pipe
            var body: some View { Text("\\(pipe.first)") }
        }
        @Test @MainActor func mounted() {
            _ = Child().provide { HapticsLayer(impact: {}) }
        }
        @Test @MainActor func unprovedView() {
            _ = AnyView(Text("opaque"))
        }
        @Test @MainActor func unprovedUIKit() {
            _ = UIHostingController(rootView: Text("opaque"))
        }
        enum Failure: Error { case missing }
        func throwsTyped() throws(Failure) { throw .missing }
        @Test func raises() throws {
            try throwsTyped()
        }
        @Effect func opaque() async throws -> Int {
            try JSONDecoder().decode(Int.self, from: Data())
        }
        @Effect func operation() async {}
        func discards() {
            _ = Task { 42 }
            let _ = Task.detached { 42 }
            _ = operation as () async -> Void
        }
        func escape(_ turn: BadPipe.Snapshot) -> BadPipe.Snapshot {
            return turn
        }
        """

        private static let opaqueRoutes = """
        import SwiftUI

        @MainActor public func opaqueFactory() -> some View { Text("outside the analyzed sources") }
        """

        private static let pilotNegative = """
        import EffectSwift
        import EffectSwiftTesting
        import Foundation
        import Testing

        @Service protocol PilotHaptics: Sendable {
            func impact() async
            func selection() async
        }

        nonisolated(unsafe) var ambient = 0

        @Pipe struct Pilot {
            var body: some Pipeline {
                Event(\\.frame, Int.self)
                Event(\\.arm)
                Scan(\\.keyboard, Int.self, emits: \\.arm, initial: 0, survives: "OS keyboard") { state, turn in
                    (turn.frame ?? state + ambient, turn.frame != nil)
                }
                Map(\\.position, Int.self) { turn in turn.keyboard + Int(Date().timeIntervalSince1970) }
                Effect(on: \\.arm, strategy: .merge, survives: "committed") { _ in
                    await use(PilotHaptics.self).selection()
                }
            }
        }

        @Test @MainActor func noHaptics() { _ = TestPipe(Pilot()) }
        @Test @MainActor func incompleteHaptics() {
            _ = TestPipe(Pilot()) { PilotHapticsLayer(impact: {}) }
        }
        """

        private static let positive = """
        import EffectSwift
        import EffectSwiftTesting
        import SwiftUI
        import Testing

        @Service protocol Haptics: Sendable {
            func impact() async
            func selection() async
        }
        @Layer(for: Haptics.self) struct LiveHaptics: Haptics {
            func impact() async {}
            func selection() async {}
        }

        struct Counter: Equatable {
            var value: Int
            mutating func increment() { value += 1 }
        }

        func next() -> Int {
            var copy = Counter(value: 0)
            copy.increment()
            return copy.value
        }

        @Pipe struct Replay {
            var body: some Pipeline {
                Input(\\.value, Int.self, initial: next())
                Event(\\.tap)
                Output(\\.number, Int.self) { turn in turn.value }
                Effect(on: \\.tap, strategy: .merge, survives: "fixture") { turn in
                    _ = turn.now == turn.now
                    await use(Haptics.self).impact()
                }
            }
        }

        struct Child: View {
            @PipeState(Replay.self) var pipe
            var body: some View { Text("\\(pipe.number)") }
        }
        struct Parent: View {
            var body: some View { Child() }
        }

        @Test @MainActor func mounted() async {
            _ = Parent().provide {
                LiveHaptics()
                LiveTime()
            }
            let pipe = Replay()
            _ = TestPipe(pipe) {
                HapticsLayer(impact: {})
                TestClock()
            }
            let task = Task { 42 }
            _ = await task.value
        }

        @Effect func fetchCount() async -> Int { 42 }
        @Test func structured() async {
            async let first = fetchCount()
            _ = await first
        }

        enum FirstFailure: Error { case invalid }
        enum SecondFailure: Error { case offline }
        func first() throws(FirstFailure) { throw .invalid }
        func second() throws(SecondFailure) { throw .offline }
        func both() throws { try first(); try second() }
        @Test func narrowed() async {
            do { try both() } catch is FirstFailure {} catch is SecondFailure {} catch {}
        }
        """

        private static let reviewRegressions = """
        import EffectSwift
        import Foundation
        import RouteDependency
        import SwiftUI
        import Testing

        enum ComputeError: Error { case bad }
        protocol Computer: Sendable { func compute() throws(ComputeError) -> Int }
        struct ImpureComputer: Computer {
            func compute() throws(ComputeError) -> Int { Int(Date().timeIntervalSince1970) }
        }
        func run<C: Computer>(_ computer: C) -> Int { (try? computer.compute()) ?? 0 }

        @Pipe struct ReviewPipe {
            var body: some Pipeline {
                Event(\\.tap)
                Map(\\.result, Int.self) { _ in run(ImpureComputer()) + externalFlag }
                Effect(on: \\.tap, strategy: .merge, survives: "test") { _ in await schedule() }
            }
        }

        @MainActor func schedule() async {
            DispatchQueue.main.asyncAfter(deadline: .now()) {}
            _ = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in }
            _ = NotificationCenter.default.addObserver(forName: nil, object: nil, queue: nil) { _ in }
            let pending = Task { 42 }
            _ = await pending.value
        }
        @Effect @MainActor func markedEffect() async { await schedule() }
        func throwingTask() {
            let pending = Task { throw ComputeError.bad }
            _ = pending
        }
        func fails() throws(ComputeError) { throw .bad }
        func force() { try! fails() }

        struct Nested: View {
            var body: some View { EmptyView().provide { LiveTime() } }
        }
        struct TestScene: Scene {
            var body: some Scene { WindowGroup { Nested().provide { LiveTime() } } }
        }
        @Test @MainActor func testRoot() { _ = Nested().provide { LiveTime() } }
        """
    }

    struct Finding: Decodable {
        let chain: [String]
        let column: Int
        let file: String
        let line: Int
        let message: String
        let rule: String
    }

    private final class LintBundleMarker {}

    final class IndexedFixture {
        let directory: URL
        let receipt: URL
        let source: URL
        private let additionalRoot: URL?
        private let index: URL
        private var lintArguments: [String] {
            let selection = additionalRoot.map { ["--source-root", $0.path, "--module", "JoyTests"] } ?? []
            return ["--index-store", index.path, "--source-root", source.deletingLastPathComponent().path,
                    "--swift", swift, "--module", "Fixture"] + selection
        }

        private let swift: String
        private let tool: URL

        init(dependency: String? = nil, joyTest: String? = nil, simulator: Bool = false, source text: String) throws {
            let manager = FileManager.default
            var bin = Bundle(for: LintBundleMarker.self).bundleURL.deletingLastPathComponent()
            while bin.path != "/", !manager.isExecutableFile(atPath: bin.appending(path: "effect-lint").path) {
                bin.deleteLastPathComponent()
            }
            tool = bin.appending(path: "effect-lint")
            guard manager.isExecutableFile(atPath: tool.path) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: tool.path])
            }
            guard let worktree = ProcessInfo.processInfo.environment["APPLE_WORKTREE_ROOT"] else {
                throw CommandResult(errors: "Run this suite through scripts/apple-tools/swift.", output: "", status: 2)
            }
            let repo = URL(fileURLWithPath: worktree, isDirectory: true)
            let scratch = repo.appending(
                path: ".build-storage/apple/swift/effect-lint/fixtures/\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(
                at: scratch.appending(path: "Sources"),
                withIntermediateDirectories: true
            )
            directory = scratch
            source = scratch.appending(path: "Sources").appending(path: "Fixture.swift")
            additionalRoot = joyTest.map { _ in scratch.appending(path: "Joy") }
            var inputs = [(module: "Fixture", source: source)]
            if let additionalRoot, let joyTest {
                let folder = additionalRoot.appending(path: "Tests/JoyTests")
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appending(path: "Pilot.swift")
                try joyTest.write(to: file, atomically: true, encoding: .utf8)
                inputs.append((module: "JoyTests", source: file))
            }
            index = scratch.appending(path: "index")
            receipt = scratch.appending(path: "receipt.json")
            let compiler = try run(URL(fileURLWithPath: "/usr/bin/xcrun"), ["--find", "swift"], at: scratch)
            try compiler.check()
            swift = compiler.output.trimmingCharacters(in: .whitespacesAndNewlines)
            try text.write(to: source, atomically: true, encoding: .utf8)
            try lint(mode: "capture").check()
            let developer = try run(URL(fileURLWithPath: "/usr/bin/xcode-select"), ["-p"], at: scratch)
            try developer.check()
            let platform = simulator ? "iPhoneSimulator" : "MacOSX"
            let frameworks = developer.output.trimmingCharacters(in: .whitespacesAndNewlines)
                + "/Platforms/\(platform).platform/Developer/Library/Frameworks"
            var destination: [String] = []
            if simulator {
                let sdk = try run(
                    URL(fileURLWithPath: "/usr/bin/xcrun"), ["--sdk", "iphonesimulator", "--show-sdk-path"], at: scratch
                )
                try sdk.check()
                destination = ["-sdk", sdk.output.trimmingCharacters(in: .whitespacesAndNewlines),
                               "-target", "arm64-apple-ios18.0-simulator"]
            }
            if let dependency {
                let dependencySource = scratch.appending(path: "RouteDependency.swift")
                try dependency.write(to: dependencySource, atomically: true, encoding: .utf8)
                let compile = try run(URL(fileURLWithPath: "/usr/bin/env"), [
                    "node", repo.appending(path: "scripts/apple-tools/swiftc").path, "-swift-version", "6",
                    "-emit-module", "-module-name", "RouteDependency", dependencySource.path,
                    "-emit-module-path", scratch.appending(path: "RouteDependency.swiftmodule").path,
                ], at: scratch)
                try compile.check()
            }
            for input in inputs {
                let compile = try run(URL(fileURLWithPath: "/usr/bin/env"), [
                    "node", repo.appending(path: "scripts/apple-tools/swiftc").path, "-swift-version", "6",
                    "-parse-as-library", "-c", "-module-name", input.module, "-I", bin.appending(path: "Modules").path,
                    "-I", scratch.path,
                    "-F", frameworks, "-load-plugin-executable",
                    bin.appending(path: "EffectSwiftMacros-tool").path + "#EffectSwiftMacros",
                    "-load-plugin-library",
                    URL(fileURLWithPath: swift).deletingLastPathComponent().deletingLastPathComponent()
                        .appending(path: "lib/swift/host/plugins/testing/libTestingMacros.dylib").path,
                    "-index-store-path", index.path, "-index-include-locals", input.source.path, "-o",
                    scratch.appending(path: input.module + ".o").path,
                ] + destination, at: scratch)
                try compile.check()
            }
            try lint(mode: "seal").check()
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }

        func lint(_ extra: String..., mode: String? = nil, useReceipt: Bool = true) throws -> CommandResult {
            try run(
                tool, lintArguments + ["--format", "json"] + (useReceipt ? ["--receipt", receipt.path] : [])
                    + (mode.map { ["--receipt-mode", $0] } ?? []) + extra,
                at: directory
            )
        }

        func lintBatch(_ lanes: [[String]]) throws -> CommandResult {
            let arguments = lanes.map { lintArguments + ["--receipt", receipt.path] + $0 }
            let json = try JSONEncoder().encode(arguments)
            return try run(tool, ["--batch", String(decoding: json, as: UTF8.self)], at: directory)
        }
    }

    struct CommandResult: Error {
        var details: String {
            "exit \(status)\n\(output)\n\(errors)"
        }

        let errors: String
        let output: String
        let status: Int32

        func check() throws {
            guard status == 0 else { throw self }
        }
    }

    private func run(_ executable: URL, _ arguments: [String], at directory: URL) throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["APPLE_COMPILATION_CACHE"] = "0"
        process.environment = environment
        let output = Pipe()
        let errorFile = directory.appending(path: "stderr.log")
        try Data().write(to: errorFile)
        let errors = try FileHandle(forWritingTo: errorFile)
        defer { try? errors.close() }
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let stdout = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let stderr = try Data(contentsOf: errorFile)
        return CommandResult(errors: String(decoding: stderr, as: UTF8.self),
                             output: String(decoding: stdout, as: UTF8.self),
                             status: process.terminationStatus)
    }
#endif
