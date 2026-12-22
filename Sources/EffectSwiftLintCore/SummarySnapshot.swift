#if os(macOS)
    import Foundation

    struct SummarySnapshot {
        let text: String

        init(analyzer: Analyzer, roots: SourceRoots) {
            var lines: [String] = []
            var entries: [String: [(site: Site, description: String, contract: String)]] = [:]
            for scope in analyzer.graph.scopes.values {
                let requirements = analyzer.serviceSummaries[scope.id] ?? []
                let errors = analyzer.summaries[scope.id] ?? []
                guard scope.effect || scope.stage != nil || scope.pipe || scope.throwsClause ||
                    !requirements.isEmpty || !errors.isEmpty else { continue }
                let relative = roots.relative(scope.site.file)
                let key = relative + "::" + (scope.semanticName.isEmpty ? scope.name : scope.semanticName)
                let kind = scope.pipe ? "pipe" : (scope.stage == nil ? "symbol" : "stage")
                let needs = requirements.sorted().joined(separator: " | ")
                let raises = Set(errors.map(\.name)).sorted().joined(separator: " | ")
                let contract = "R=\(needs.isEmpty ? "∅" : needs) E=\(raises.isEmpty ? "Never" : raises)"
                entries[key, default: []].append((scope.site, "\(kind) \(scope.name)", contract))
            }
            for (key, matches) in entries {
                for (index, entry) in matches.sorted(by: { $0.site.coordinate < $1.site.coordinate }).enumerated() {
                    let suffix = matches.count == 1 ? "" : "#\(index + 1)"
                    lines.append("\(entry.description) [\(key)\(suffix)] \(entry.contract)")
                }
            }
            text = (["# EffectSwift summaries v2"] + lines.sorted()).joined(separator: "\n") + "\n"
        }

        func drift(from path: String) throws -> [String] {
            guard FileManager.default.fileExists(atPath: path) else {
                return ["effect-lint: summary snapshot missing: \(path)"]
            }
            let expected = try String(contentsOfFile: path, encoding: .utf8)
            guard expected != text else { return [] }
            let old = Set(expected.split(separator: "\n").map(String.init))
            let new = Set(text.split(separator: "\n").map(String.init))
            let changes = old.subtracting(new).sorted().map { "- \($0)" } + new.subtracting(old).sorted()
                .map { "+ \($0)" }
            return ["effect-lint: summary drift in \(path)"] +
                (changes.isEmpty ? ["  ordering, duplicate lines, or whitespace changed"] : changes)
        }
    }
#endif
