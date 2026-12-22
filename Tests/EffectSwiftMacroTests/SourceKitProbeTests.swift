#if os(macOS)
    import Darwin
    import Foundation
    import Testing

    @Suite(.serialized)
    struct SourceKitProbeTests {
        @Test(arguments: [
            (["client"], "turn.raw /*pure*/", ["raw", "delayed", "pair", "now", "sample"], "turn."),
            (["client"], "turn.animationOnly /*animation*/", ["animationOnly"], "turn."),
            (["client", "pair", "begin"], "turn.sample.raw /*sample*/", ["raw", "delayed"], "turn.sample."),
            (["client"], "turn.now /*clock*/", ["now"], "turn."),
            ([], "turn.client /*carry*/", ["client", "raw", "sample"], "turn."),
            ([], "turn.delayed /*delay*/", ["delayed"], "turn."),
            ([], "turn.pair /*pair*/", ["pair"], "turn."),
            (["pair", "delayed"], "Probe.Inputs().raw /*inputAddress*/", ["raw", "begin", "client"], "Probe.Inputs()."),
            ([], "Probe.Signals().pair /*signalAddress*/", ["pair", "raw", "delayed"], "Probe.Signals()."),
        ])
        func completion(absent: [String], anchor: String, expected: [String], prefix: String) throws {
            let session = try SourceKitSession.shared.get()
            let range = try #require(Self.fixture.range(of: anchor))
            let source = Self.fixture.replacingCharacters(in: range, with: prefix)
            let offset = Self.fixture[..<range.lowerBound].utf8.count + prefix.utf8.count
            let response = try session.request("source.request.codecomplete", offset: offset, source: source)
            let rows = response.split(separator: "\n").filter { $0.contains("key.description:") }
            for name in expected {
                #expect(
                    rows.contains { $0.contains("\"\(name)\"") },
                    Comment(rawValue: response.prefix(2500).description)
                )
            }
            for name in absent {
                #expect(!rows.contains { $0.contains("\"\(name)\"") })
            }
            #expect(!rows.contains { $0.contains(" async") })
            #expect(!response.contains("key.is_async:"))
        }

        @Test(arguments: [
            ("turn.raw /*pure*/", "raw", "Int"),
            ("turn.sample.raw /*sample*/", "raw", "Int"),
            ("turn.now /*clock*/", "now", "ContinuousClock.Instant"),
            ("turn.client /*carry*/", "client", "Client?"),
            ("turn.delayed /*delay*/", "delayed", "Int"),
            ("turn.pair /*pair*/", "pair", "PipePair<Int>?"),
            ("Probe.Inputs().raw /*inputAddress*/", "raw", "Slot<"),
            ("Probe.Signals().pair /*signalAddress*/", "pair", "PairSlot<"),
        ])
        func hover(anchor: String, member: String, type: String) throws {
            let session = try SourceKitSession.shared.get()
            let range = try #require(Self.fixture.range(of: anchor))
            let member = try #require(Self.fixture.range(of: member, range: range))
            let response = try session.request(
                "source.request.cursorinfo",
                offset: Self.fixture[..<member.lowerBound].utf8.count,
                source: Self.fixture
            )
            let typename = response.split(separator: "\n").first { $0.contains("key.typename:") }
            #expect(typename?.contains(type) == true, Comment(rawValue: response.prefix(2000).description))
        }

        @Test(arguments: [
            ("turn.raw /*pure*/", "turn.raww"),
            ("turn.sample.raw /*sample*/", "turn.sample.raww"),
            ("turn.delayed /*delay*/", "turn.delayedd"),
            ("turn.pair /*pair*/", "turn.pairr"),
            ("turn.reading.payload /*projection*/", "turn.reading.payloadd"),
        ])
        func typoDiagnosticsPointToTheMisspelledMember(anchor: String, typo: String) throws {
            let session = try SourceKitSession.shared.get()
            let range = try #require(Self.fixture.range(of: anchor))
            let before = Self.fixture[..<range.lowerBound]
            let line = before.filter { $0 == "\n" }.count + 1
            let memberOffset = typo.utf8.count - (typo.split(separator: ".").last?.utf8.count ?? 0)
            let column = (before.split(separator: "\n", omittingEmptySubsequences: false).last?.utf8.count ?? 0) +
                memberOffset + 1
            let source = Self.fixture.replacingCharacters(in: range, with: typo)
            _ = try session.request("source.request.editor.open", offset: 0, source: source)
            defer { _ = try? session.request("source.request.editor.close", offset: 0, source: "") }
            let response = try session.request("source.request.diagnostics", offset: 0, source: source)
            let lines = response.split(whereSeparator: \.isNewline)
            let errors = lines.indices.filter { lines[$0].contains("source.diagnostic.severity.error") }
            try #require((1 ... 2).contains(errors.count), Comment(rawValue: response.prefix(2500).description))
            for (position, index) in errors.enumerated() {
                let indentation = lines[index].prefix(while: \.isWhitespace)
                let preceding = lines.prefix(index).reversed().prefix { $0.hasPrefix(indentation) }
                let following = lines.dropFirst(index + 1).prefix { $0.hasPrefix(indentation) }
                let fields = (Array(preceding) + following)
                    .filter { $0.dropFirst(indentation.count).hasPrefix("key.") }
                    .map { $0.dropFirst(indentation.count) }
                #expect(fields.contains("key.line: \(line),"), Comment(rawValue: response.prefix(2500).description))
                #expect(fields.contains("key.column: \(column),"), Comment(rawValue: response.prefix(2500).description))
                if position == 1 {
                    // Swift can echo the macro's error when it type-checks the same member.
                    #expect(fields.contains("key.id: \"could_not_find_value_member\","))
                }
            }
        }

        @Test(arguments: [
            ("#if DEBUG\nEvent(\\.debug)\n#endif", "Use an immutable let configuration"),
            (
                "switch true { case true: Map(\\.specific, Int.self) { _ in 1 }; case false: Map(\\.other, Int.self) { _ in 2 } }; Output(\\.out, Int.self) { $0.specific }",
                "available only within its pipeline branch"
            ),
            ("Map(\\.out, Int.self, Self.derive)", "requires an inline closure"),
            ("Output(\\.out, Int.self, animation: Self.anim) { _ in 0 }", "requires an inline closure"),
            ("Scan(\\.out, Int.self, initial: 0, survives: \"test\", Self.fold)", "requires an inline closure"),
            (
                "Scan(\\.out, Int.self, initial: 0, onReset: Self.reset, reset: \\.begin) { state, _ in state }",
                "requires an inline closure"
            ),
            ("Loop(\\.begin, Self.command)", "requires an inline closure"),
            ("Effect(on: \\.begin, strategy: .merge, survives: \"test\", Self.run)", "requires an inline closure"),
            ("Map(\\.out, Int.self) { turn in turn.sample._frame.client! }", "Unknown snapshot field '_frame'"),
            ("Map(\\.out, Int.self) { turn in Self.read(turn.sample._frame) }", "Unknown snapshot field '_frame'"),
            ("Map(\\.out, Int.self) { turn in Self.read(turn.sample) }", "Read an individual snapshot field directly"),
            ("Map(\\.out, Int.self) { turn in turn.extensionValue }", "Unknown snapshot field 'extensionValue'"),
            ("Pairwise(\\.pair, of: \\.delayed)", "Pairwise cannot trigger on Delay"),
            (
                "Effect(on: \\.delayed, strategy: .merge, survives: \"test\") { _, _ in }",
                "Effect cannot trigger on Delay"
            ),
        ])
        func stageMisuseFailsToTypeCheck(_ stage: String, _ message: String) throws {
            let session = try SourceKitSession.shared.get()
            let diagnostics = try session.typeCheck("""
            import EffectSwift
            import SwiftUI

            @Pipe struct Misuse {
                var body: some Pipeline {
                    Event(\\.begin)
                    Input(\\.raw, Int.self, initial: 1)
                    Delay(\\.delayed, Int.self, initial: 0, of: \\.raw)
                    Carry(\\.client, Int.self)
                    \(stage)
                }

                static func anim(_ turn: Snapshot) -> Animation? { .linear }
                static func command(_ turn: Snapshot) -> Bool { false }
                static func derive(_ turn: Snapshot) -> Int { turn.raw }
                static func fold(_ state: Int, _ turn: Snapshot) -> Int { state + turn.raw }
                static func read<T>(_ value: T) -> Int { 0 }
                static func reset(_ state: Int) -> Int { 0 }
                static func run(_ turn: EffectSnapshot) async {}
            }

            extension Misuse.Snapshot {
                var extensionValue: Int { raw }
            }
            """)
            #expect(diagnostics.contains(message), Comment(rawValue: diagnostics))
        }

        @Test
        func handleCompletesOnlyOutputReadsAndSingleSends() throws {
            let session = try SourceKitSession.shared.get()
            let range = try #require(Self.fixture.range(of: "sheet.count /*handleOutput*/"))
            let source = Self.fixture.replacingCharacters(in: range, with: "sheet.")
            let offset = Self.fixture[..<range.lowerBound].utf8.count + "sheet.".utf8.count
            let response = try session.request("source.request.codecomplete", offset: offset, source: source)
            let rows = response.split(separator: "\n").filter { $0.contains("key.description:") }
            let descriptions = rows.compactMap { $0.split(separator: "\"").dropFirst().first }
            let names = descriptions.filter { $0 != "self" }.map { $0.prefix(while: { $0 != "(" }) }
            #expect(Set(names) == ["count", "flag", "send"], Comment(rawValue: response.prefix(3500).description))
            #expect(names.filter { $0 == "send" }.count == 2)
            #expect(!rows.contains { $0.contains(" async") })
            #expect(!response.contains("key.is_async:"))
        }

        @Test(arguments: [
            ("sheet.count /*handleOutput*/", "count", "Int"),
            ("sheet.flag /*handleFlag*/", "flag", "Bool"),
            ("sheet.send(\\.begin) /*handleSend*/", "send", "EventSlot"),
        ])
        func handleHoverHasConcreteSynchronousTypes(anchor: String, member: String, type: String) throws {
            let session = try SourceKitSession.shared.get()
            let range = try #require(Self.fixture.range(of: anchor))
            let member = try #require(Self.fixture.range(of: member, range: range))
            let response = try session.request(
                "source.request.cursorinfo",
                offset: Self.fixture[..<member.lowerBound].utf8.count,
                source: Self.fixture
            )
            let typename = response.split(separator: "\n").first { $0.contains("key.typename:") }
            #expect(typename?.contains(type) == true, Comment(rawValue: response.prefix(2500).description))
            #expect(typename?.contains("async") == false)
        }

        @Test
        func handleCannotExposeMutableOutputs() throws {
            let session = try SourceKitSession.shared.get()
            let source = Self.fixture + """

            @MainActor func bypass(_ handle: PipeHandle<Probe>) {
                handle[dynamicMember: \\.self].publish(animations: [:], frame: Probe.Frame())
            }
            """
            let diagnostics = try session.typeCheck(source)
            #expect(diagnostics.contains("Equatable"), Comment(rawValue: diagnostics))
        }

        fileprivate static let fixture = """
        import EffectSwift
        import SwiftUI

        struct Client: Sendable {}
        struct Reading: Equatable, Sendable { let payload: Int }

        @Pipe
        struct Probe {
            var body: some Pipeline {
                Input(\\.animationOnly, Bool.self, initial: false)
                Input(\\.raw, Int.self, initial: 1)
                Input(\\.offset, Int.self, initial: 2)
                Input(\\.reading, Reading.self, initial: Reading(payload: 1))
                Event(\\.begin)
                Carry(\\.client, Client.self)
                Delay(\\.delayed, Int.self, initial: 0, of: \\.offset)
                Pairwise(\\.pair, of: \\.raw)
                Map(\\.pure, Int.self) { turn in turn.raw /*pure*/ }
                Map(\\.quiet, Int.self) { turn in turn.sample.raw /*sample*/ }
                Output(\\.count, Int.self, animation: { turn in
                    turn.animationOnly /*animation*/ ? .linear : nil
                }) { turn in turn.raw }
                Output(\\.flag, Bool.self) { turn in turn.raw > 0 }
                Map(\\.past, Int.self) { turn in turn.delayed /*delay*/ }
                Map(\\.projection, Int.self) { turn in turn.reading.payload /*projection*/ }
                Scan(\\.tick, Bool.self, initial: false, survives: "probe") { _, turn in
                    _ = turn.now /*clock*/
                    return turn.pair /*pair*/ != nil
                }
                Effect(on: \\.begin, strategy: .merge, survives: "probe") { turn in
                    _ = turn.client /*carry*/
                }
            }
        }

        struct ProbeView: View {
            @PipeState(Probe.self) private var sheet

            var body: some View {
                Text(String(sheet.count /*handleOutput*/))
                    .disabled(sheet.flag /*handleFlag*/)
                    .onTapGesture { sheet.send(\\.begin) /*handleSend*/ }
            }
        }

        func addresses() {
            _ = Probe.Inputs().raw /*inputAddress*/
            _ = Probe.Signals().pair /*signalAddress*/
        }
        """
    }

    private struct SourceKitSession: Sendable {
        private typealias Create = @convention(c) (
            UnsafePointer<CChar>,
            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
        ) -> OpaquePointer?
        private typealias Describe = @convention(c) (OpaquePointer) -> UnsafeMutablePointer<CChar>?
        private typealias Dispose = @convention(c) (OpaquePointer) -> Void
        private typealias Initialize = @convention(c) () -> Void
        private typealias Send = @convention(c) (OpaquePointer) -> OpaquePointer?

        /// The process owns this SourceKit session. Keep the library loaded until the test runner exits.
        static let shared = Result { try SourceKitSession.make() }

        private let arguments: [String]
        private let create: Create
        private let describe: Describe
        private let dispose: Dispose
        private let path: String
        private let release: Dispose
        private let send: Send

        func request(_ kind: String, offset: Int, source: String) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            func quoted(_ value: String) throws -> String {
                try String(decoding: encoder.encode(value), as: UTF8.self)
            }

            let editorOptions = kind == "source.request.editor.open" ? """
            key.enablediagnostics: 0
            key.enablesubstructure: 0
            key.enablesyntaxmap: 0
            key.syntactic_only: 1
            """ : ""
            let yaml = try """
            key.request: \(kind)
            key.name: \(quoted(path))
            key.sourcefile: \(quoted(path))
            key.sourcetext: \(quoted(source))
            key.offset: \(offset)
            \(editorOptions)
            key.compilerargs:
            \(arguments.map { try "  - " + quoted($0) }.joined(separator: "\n"))
            """
            var failure: UnsafeMutablePointer<CChar>?
            defer { free(failure) }
            guard let request = yaml.withCString({ create($0, &failure) }) else {
                throw ProbeError(detail: failure.map { String(cString: $0) } ?? yaml)
            }
            defer { release(request) }
            let response = try #require(send(request))
            defer { dispose(response) }
            let description = try #require(describe(response))
            defer { free(description) }
            return String(cString: description)
        }

        func typeCheck(_ source: String) throws -> String {
            let probe = URL(fileURLWithPath: path).deletingLastPathComponent().appending(path: "Invalid.swift")
            try source.write(to: probe, atomically: true, encoding: .utf8)
            let root = try #require(ProcessInfo.processInfo.environment["APPLE_WORKTREE_ROOT"])
            let process = Process()
            let output = Pipe()
            process.arguments = ["node", root + "/scripts/apple-tools/swiftc", "-typecheck", "-parse-as-library"]
                + arguments.dropLast() + [probe.path]
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.standardError = output
            try process.run()
            let diagnostics = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 1)
            return String(decoding: diagnostics, as: UTF8.self)
        }

        private static func make() throws -> Self {
            let compiler = try URL(fileURLWithPath: xcrun(["--find", "swiftc"]))
            let library = compiler.deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "lib/sourcekitdInProc.framework/sourcekitdInProc")
            guard let handle = dlopen(library.path, RTLD_LOCAL | RTLD_NOW) else {
                throw ProbeError(detail: String(cString: dlerror()))
            }
            func symbol<T>(_ name: String, _: T.Type) throws -> T {
                guard let address = dlsym(handle, "sourcekitd_" + name) else { throw ProbeError(detail: name) }
                return unsafeBitCast(address, to: T.self)
            }

            let manager = FileManager.default
            var build = Bundle(for: ProbeBundleMarker.self).bundleURL.deletingLastPathComponent()
            while build.path != "/", !manager.fileExists(atPath: build.appending(path: "EffectSwiftMacros-tool").path) {
                build.deleteLastPathComponent()
            }
            let plugin = build.appending(path: "EffectSwiftMacros-tool").path
            guard manager.isExecutableFile(atPath: plugin)
            else { throw ProbeError(detail: "EffectSwiftMacros-tool was not built.") }
            let work = build.appending(path: "EffectSwiftSourceKitProbes", directoryHint: .isDirectory)
            try manager.createDirectory(at: work, withIntermediateDirectories: true)
            let path = work.appending(path: "Probe.swift").path
            try SourceKitProbeTests.fixture.write(toFile: path, atomically: true, encoding: .utf8)
            let args = try [
                "-swift-version", "6", "-module-name", "EffectSwiftSourceKitProbe",
                "-sdk", xcrun(["--sdk", "macosx", "--show-sdk-path"]),
                "-I", build.appending(path: "Modules").path,
                "-load-plugin-executable", plugin + "#EffectSwiftMacros",
                "-module-cache-path", work.appending(path: "ModuleCache").path,
                path,
            ]
            try symbol("initialize", Initialize.self)()
            return try Self(
                arguments: args,
                create: symbol("request_create_from_yaml", Create.self),
                describe: symbol("response_description_copy", Describe.self),
                dispose: symbol("response_dispose", Dispose.self),
                path: path,
                release: symbol("request_release", Dispose.self),
                send: symbol("send_request_sync", Send.self)
            )
        }

        private static func xcrun(_ arguments: [String]) throws -> String {
            let pipe = Pipe()
            let process = Process()
            process.arguments = arguments
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw ProbeError(detail: arguments.joined(separator: " ")) }
            return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private final class ProbeBundleMarker: NSObject {}

    private struct ProbeError: Error {
        let detail: String
    }
#endif
