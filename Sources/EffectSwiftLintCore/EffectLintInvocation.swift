#if os(macOS)
    import Dispatch
    import Foundation
    import SwiftParser
    import SwiftSyntax
    import Synchronization

    package struct EffectLintInvocation: Sendable {
        package var config: String?
        package var dumpIndex = false
        package var format = "xcode"
        package var indexStore = ""
        package var modules: [String] = []
        package var receipt: String?
        package var receiptMode: ReceiptMode?
        package var sourceRoots: [String] = []
        package var stats = false
        package var summaries: String?
        package var swift: String?
        package var verifySummaries: String?

        /// A lane captures its sources in `RECEIPT.pending` before SwiftPM builds
        /// it, then seals the capture against the new index units into `RECEIPT`.
        /// Units unchanged since the prior sealed receipt keep their proof.
        package enum ReceiptMode: String, CaseIterable, Sendable {
            case capture
            case seal
        }

        package init() {}

        package func run() throws -> Int32 {
            try run(library: nil)
        }

        package static func runBatch(_ invocations: [Self]) throws -> Int32 {
            guard let first = invocations.first, let compiler = first.swift,
                  invocations.allSatisfy({ $0.swift == compiler })
            else { throw LintError("batch lanes require the same explicit --swift PATH") }
            let path = URL(fileURLWithPath: compiler).resolvingSymlinksInPath().path
            let library = try IndexStoreReader.Library(compiler: path)
            let status = Mutex<Int32>(0)
            DispatchQueue.concurrentPerform(iterations: invocations.count) { index in
                let result: Int32
                do {
                    result = try invocations[index].run(library: library)
                } catch {
                    Self.report("effect-lint: \(error)")
                    result = Self.status(for: error)
                }
                status.withLock { current in
                    switch (current, result) {
                    case (2, _), (_, 2): current = 2
                    case (3, _), (_, 3): current = 3
                    case (1, _), (_, 1): current = 1
                    default: current = 0
                    }
                }
            }
            return status.withLock { $0 }
        }

        /// Exit 3 marks a stale index or receipt, which a lane rebuild fixes;
        /// every other failure exits 2.
        package static func status(for error: any Error) -> Int32 {
            error is StaleIndexError ? 3 : 2
        }

        private func run(library: IndexStoreReader.Library?) throws -> Int32 {
            guard verifySummaries == nil || receipt != nil else {
                throw LintError("--verify-summaries requires a sealed --receipt PATH")
            }
            guard verifySummaries == nil || receiptMode == nil else {
                throw LintError("--verify-summaries cannot be combined with --receipt-mode")
            }
            guard receiptMode == nil || receipt != nil else {
                throw LintError("--receipt-mode requires --receipt PATH")
            }
            guard ["xcode", "json"].contains(format) else { throw LintError("expected --format xcode or json") }
            let clock = ContinuousClock()
            let started = clock.now
            let compiler = try swift ?? IndexStoreReader.findSwift()
            let compilerPath = URL(fileURLWithPath: compiler).resolvingSymlinksInPath().path
            guard FileManager.default.isExecutableFile(atPath: compilerPath) else {
                throw LintError("Swift compiler is not executable: \(compilerPath)")
            }
            let roots = try SourceRoots(sourceRoots)
            let selected = Set(modules)
            func indexReader() throws -> IndexStoreReader {
                try IndexStoreReader(
                    library: library ?? IndexStoreReader.Library(compiler: compilerPath),
                    path: indexStore
                )
            }

            if receiptMode == .capture, let receipt {
                if FileManager.default.fileExists(atPath: receipt) {
                    let prior = try Self.readReceipt(receipt)
                    _ = try prior.verifiedUnitDigest(index: indexStore)
                    let files = try indexReader().read(
                        dumpUnits: false, loadOccurrences: false, modules: selected, roots: roots,
                        unitNames: prior.unitCatalog?.selected
                    )
                    try prior.checkStoredIndex(files: files, index: indexStore, roots: roots)
                }
                var capture = try FreshnessReceipt.capture(
                    compiler: compilerPath, files: [], index: indexStore, modules: selected, roots: roots
                )
                let pending = receipt + ".pending"
                if FileManager.default.fileExists(atPath: pending) {
                    try capture.keepUnchangedCaptureDates(from: Self.readReceipt(pending))
                }
                try capture.write(to: pending)
                return 0
            }
            let sealing = receiptMode == .seal
            let previous = try receipt.map { try Self.readReceipt(sealing ? $0 + ".pending" : $0) }
            let catalog = sealing ? nil : previous?.unitCatalog
            let unitDigest = try sealing ? nil : previous?.verifiedUnitDigest(index: indexStore)
            let files = try indexReader().read(
                dumpUnits: dumpIndex,
                loadOccurrences: !sealing,
                modules: selected,
                roots: roots,
                unitNames: dumpIndex ? nil : catalog?.selected
            )
            try FreshnessReceipt.checkCoverage(files: files, index: indexStore, modules: selected, roots: roots)
            if let previous, let receipt {
                let current = try FreshnessReceipt.capture(
                    capturedAt: previous.capturedAt,
                    compiler: compilerPath,
                    files: files,
                    index: indexStore,
                    modules: selected,
                    roots: roots,
                    unitDigest: sealing ? FreshnessReceipt.unitDigest(index: indexStore) : unitDigest
                )
                if sealing {
                    let prior = FileManager.default.fileExists(atPath: receipt) ? try Self.readReceipt(receipt) : nil
                    try previous.checkBuild(current, files: files, index: indexStore, prior: prior, roots: roots)
                    try current.write(to: receipt)
                    try FileManager.default.removeItem(atPath: receipt + ".pending")
                    return 0
                }
                try previous.check(current, sealing: false)
            }
            let indexed = clock.now
            if dumpIndex {
                for file in files {
                    print(file.path)
                    for occurrence in file.occurrences {
                        let relations = occurrence.relations
                            .map { "\($0.roles.rawValue):\($0.symbol.name):\($0.symbol.usr)" }.joined(separator: " ")
                        print(
                            "\(occurrence.coordinate.line):\(occurrence.coordinate.column) \(occurrence.roles.rawValue) \(occurrence.symbol.kind) \(occurrence.symbol.properties) \(occurrence.symbol.name) \(occurrence.symbol.usr) \(relations)"
                        )
                    }
                }
                return 0
            }
            let graph = Graph()
            let sources = try files.map { file in
                let bytes = try Data(contentsOf: URL(fileURLWithPath: file.path))
                try previous?.checkSource(file.path, data: bytes, roots: roots)
                guard let source = String(data: bytes, encoding: .utf8) else {
                    throw LintError("invalid UTF-8 source: \(file.path)")
                }
                return source
            }
            let inputBytes = sources.reduce(0) { $0 + $1.utf8.count }
            // Every selected file is analyzed; source text never selects the checks.
            for file in files {
                graph.ingest(file)
            }
            graph.resolveExtensions()
            let trees = try Self.parse(sources)
            let parsed = clock.now
            for (file, tree) in zip(files, trees) {
                SourceModel(file: file, graph: graph, roots: roots, tree: tree).build(tree)
            }
            let modeled = clock.now
            let config = try config.map { try JSONDecoder().decode(
                RulesConfig.self,
                from: Data(contentsOf: URL(fileURLWithPath: $0))
            ) }
            let analyzer = Analyzer(configuration: config ?? RulesConfig(), graph: graph)
            analyzer.run()
            let finished = clock.now
            let findings = analyzer.diagnostics.sorted {
                ($0.file, $0.line, $0.column, $0.rule, $0.xcode) < ($1.file, $1.line, $1.column, $1.rule, $1.xcode)
            }
            if format == "json" {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                try FileHandle.standardOutput.write(encoder.encode(findings) + Data([10]))
            } else {
                for finding in findings {
                    print(finding.xcode)
                }
            }
            let snapshot = SummarySnapshot(analyzer: analyzer, roots: roots)
            let drift = try verifySummaries.map { try snapshot.drift(from: $0) } ?? []
            for detail in drift {
                Self.report(detail)
            }
            // A snapshot of a failing analysis would commit unproven contracts.
            if let summaries, drift.isEmpty, findings.isEmpty {
                try snapshot.text.write(toFile: summaries, atomically: true, encoding: .utf8)
            }
            if stats {
                Self
                    .report(
                        "files=\(files.count) bytes=\(inputBytes) occurrences=\(files.reduce(0) { $0 + $1.occurrences.count }) resolved_calls=\(graph.resolvedCalls) unresolved_calls=\(graph.unresolvedCalls) caller_relations=\(graph.relCalls) index_ms=\(Self.ms(started.duration(to: indexed))) syntax_ms=\(Self.ms(indexed.duration(to: modeled))) model_ms=\(Self.ms(parsed.duration(to: modeled))) rules_ms=\(Self.ms(modeled.duration(to: finished)))"
                    )
            }
            return findings.isEmpty && drift.isEmpty ? 0 : 1
        }

        package static func report(_ message: String) {
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }

        private static func readReceipt(_ path: String) throws -> FreshnessReceipt {
            try JSONDecoder().decode(FreshnessReceipt.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        }

        private static func parse(_ sources: [String]) throws -> [SourceFileSyntax] {
            let workers = min(8, ProcessInfo.processInfo.activeProcessorCount, sources.count)
            guard workers > 1, sources.count >= 16 else { return sources.map { Parser.parse(source: $0) } }
            // Parse independent files concurrently, then build the semantic
            // graph in path order so cross-file facts and diagnostics stay deterministic.
            let trees = Mutex<[SourceFileSyntax?]>(Array(repeating: nil, count: sources.count))
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                for index in stride(from: worker, to: sources.count, by: workers) {
                    let tree = Parser.parse(source: sources[index])
                    trees.withLock { $0[index] = tree }
                }
            }
            let parsed = trees.withLock { $0.compactMap { $0 } }
            guard parsed.count == sources.count else { throw LintError("incomplete syntax analysis") }
            return parsed
        }

        private static func ms(_ duration: Duration) -> String {
            let value = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
            return String(format: "%.3f", value)
        }
    }
#endif
