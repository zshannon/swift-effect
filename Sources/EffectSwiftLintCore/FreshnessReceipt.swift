#if os(macOS)
    import CryptoKit
    import Darwin
    import Foundation

    /// A build lane captures the inputs before invoking SwiftPM, then seals them
    /// against the resulting units. A later invocation only reads the sealed receipt.
    struct FreshnessReceipt: Codable, Equatable {
        let capturedAt: Date
        let compiler: String
        let modules: [String]
        let records: [String: String]
        var sourceCaptureDates: [String: Date]? = nil
        let sources: [String: String]
        let target: String?
        let unitCatalog: UnitCatalog?

        struct UnitCatalog: Codable, Equatable {
            let digest: String
            let selected: [String]
        }

        static func capture(capturedAt: Date = .now, compiler: String, files: [IndexedFile], index: String,
                            modules: Set<String>, roots: SourceRoots, unitDigest: String? = nil) throws -> Self
        {
            let expected = try expectedSources(modules: modules, roots: roots)
            let sources = try expected.mapValues { path in
                try digest(URL(fileURLWithPath: path))
            }
            return try Self(
                capturedAt: capturedAt, compiler: compiler, modules: modules.sorted(),
                records: fingerprints(files, index: index, roots: roots),
                sources: sources, target: targetIdentity(files),
                unitCatalog: unitDigest.map { UnitCatalog(digest: $0, selected: Set(files.map(\.unit)).sorted()) }
            )
        }

        /// SwiftPM compiles each package for its own minimum macOS version.
        /// Seal each module's exact triple, rejecting mixed builds within a module.
        static func targetIdentity(_ files: [IndexedFile]) throws -> String? {
            let targets = Set(files.map(\.target))
            if targets.count <= 1, !targets.contains("") {
                return targets.first
            }
            let byModule = Dictionary(grouping: files, by: \.module).mapValues { Set($0.map(\.target)) }
            guard targets.allSatisfy({ $0.wholeMatch(of: /arm64-apple-macosx\d+(\.\d+)*/) != nil }),
                  byModule.values.allSatisfy({ $0.count == 1 })
            else {
                throw StaleIndexError("conflicting index target triples: \(targets.sorted().joined(separator: ", "))")
            }
            return byModule.map { "\($0.key)=\($0.value.joined())" }.sorted().joined(separator: ",")
        }

        static func checkCoverage(files: [IndexedFile], index: String, modules: Set<String>, roots: SourceRoots) throws
        {
            let expected = try expectedSources(modules: modules, roots: roots)
            let indexed = Set(files.map { roots.relative($0.path) })
            let missing = Set(expected.keys).subtracting(indexed)
            let unexpected = indexed.subtracting(expected.keys)
            let absentModules = modules.subtracting(files.map(\.module))
            guard missing.isEmpty, unexpected.isEmpty, absentModules.isEmpty, !files.isEmpty else {
                throw StaleIndexError("""
                incomplete index coverage
                missing modules: \(absentModules.sorted().joined(separator: ", "))
                missing sources: \(missing.sorted().joined(separator: ", "))
                unexpected sources: \(unexpected.sorted().joined(separator: ", "))
                """)
            }
            for file in files {
                let key = roots.relative(file.path)
                if let local = roots.local(file.path), local.hasPrefix("Sources/") || local.hasPrefix("Tests/"),
                   local.split(separator: "/").dropFirst().first.map(String.init) != file.module
                {
                    throw StaleIndexError("unexpected index module \(file.module) for \(key)")
                }
                let sourceDate = try modificationDate(URL(fileURLWithPath: file.path))
                let unitDate = try modificationDate(unitURL(file, index: index))
                guard sourceDate <= unitDate else {
                    throw StaleIndexError("stale index unit for \(key)")
                }
            }
        }

        func check(_ other: Self, sealing: Bool) throws {
            guard compiler == other.compiler, modules == other.modules else {
                throw StaleIndexError("freshness receipt compiler or module selection changed")
            }
            guard sources == other.sources else {
                let changed = Set(sources.keys).union(other.sources.keys).filter { sources[$0] != other.sources[$0] }
                throw StaleIndexError("stale freshness receipt for \(changed.sorted().joined(separator: ", "))")
            }
            if sealing {
                guard target == nil, records.isEmpty,
                      unitCatalog == nil else { throw StaleIndexError("expected pre-build freshness receipt") }
            } else {
                guard target != nil, target == other.target, records == other.records,
                      unitCatalog == other.unitCatalog
                else {
                    throw StaleIndexError("freshness receipt target triple or record identities changed")
                }
            }
        }

        func checkStoredIndex(files: [IndexedFile], index: String, roots: SourceRoots) throws {
            guard try records == Self.fingerprints(files, index: index, roots: roots) else {
                throw StaleIndexError("freshness receipt record identities changed before incremental build")
            }
        }

        func verifiedUnitDigest(index: String) throws -> String? {
            guard let unitCatalog else { return nil }
            let digest = try Self.unitDigest(index: index)
            guard digest == unitCatalog.digest else {
                throw StaleIndexError("freshness receipt index unit inventory changed")
            }
            return digest
        }

        mutating func keepUnchangedCaptureDates(from previous: Self) {
            guard previous.compiler == compiler, previous.modules == modules,
                  previous.target == nil, previous.records.isEmpty else { return }
            sourceCaptureDates = Dictionary(uniqueKeysWithValues: sources.compactMap { key, hash in
                guard previous.sources[key] == hash else { return nil }
                return (key, previous.sourceCaptureDates?[key] ?? previous.capturedAt)
            })
        }

        func checkBuild(
            _ current: Self,
            files: [IndexedFile],
            index: String,
            prior: Self?,
            roots: SourceRoots
        ) throws {
            try check(current, sealing: true)
            for file in files {
                let key = roots.relative(file.path)
                if let prior, prior.compiler == current.compiler, prior.modules == current.modules,
                   prior.target == current.target, prior.sources[key] == current.sources[key],
                   prior.records[key] == current.records[key]
                {
                    continue
                }
                let start = sourceCaptureDates?[key] ?? capturedAt
                guard try Self.modificationDate(Self.unitURL(file, index: index)) >= start else {
                    throw StaleIndexError("stale index unit for \(key)")
                }
            }
        }

        func write(to path: String) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
        }

        private static func expectedSources(modules: Set<String>, roots: SourceRoots) throws -> [String: String] {
            let fm = FileManager.default
            let directories = roots.directories.flatMap { path in
                let base = URL(fileURLWithPath: path, isDirectory: true)
                let groups = ["Sources", "Tests"].map { base.appending(path: $0) }
                    .filter { fm.fileExists(atPath: $0.path) }
                if groups.isEmpty {
                    return [base]
                }
                if modules.isEmpty {
                    return groups
                }
                return groups.flatMap { group in modules.sorted().map { group.appending(path: $0) } }
                    .filter { fm.fileExists(atPath: $0.path) }
            }
            var expected = Dictionary(
                roots.files.map { (roots.relative($0), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for directory in directories {
                var error: (any Error)?
                guard let entries = fm.enumerator(
                    at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles], errorHandler: { _, failure in error = failure; return false }
                ) else {
                    throw LintError("cannot enumerate sources in \(directory.path)")
                }
                for case let source as URL in entries
                    where source.pathExtension == "swift" && source.lastPathComponent != "Package.swift"
                {
                    guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                    else { continue }
                    expected[roots.relative(source.path)] = source.path
                }
                if let error {
                    throw error
                }
            }
            return expected
        }

        private static func digest(_ url: URL) throws -> String {
            try SHA256.hash(data: Data(contentsOf: url)).description
        }

        private static func fingerprints(_ files: [IndexedFile], index: String, roots: SourceRoots) throws
            -> [String: String]
        {
            try Dictionary(uniqueKeysWithValues: files.map {
                try (roots.relative($0.path), fingerprint($0, index: index))
            })
        }

        private static func fingerprint(_ file: IndexedFile, index: String) throws -> String {
            let unit = unitURL(file, index: index)
            let record = URL(fileURLWithPath: index).appending(path: "v5/records")
                .appending(path: String(file.record.suffix(2))).appending(path: file.record)
            return try [file.unit, String(modificationDate(unit).timeIntervalSinceReferenceDate), digest(unit),
                        file.record, String(modificationDate(record).timeIntervalSinceReferenceDate), digest(record)]
                .joined(separator: " ")
        }

        /// A full read establishes which unit names participate in coverage.
        /// Bind those names to all unit bytes, including units outside the
        /// selection that could otherwise be replaced with conflicting units.
        static func unitDigest(index: String) throws -> String {
            let directory = index + "/v5/units/"
            let descriptor = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else { throw LintError("cannot open index units in \(directory)") }
            defer { close(descriptor) }
            let names = try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
            let separator = Data([0])
            return try withUnsafeTemporaryAllocation(byteCount: 32 * 1024, alignment: 1) { buffer in
                var hash = SHA256()
                for name in names {
                    let unit = openat(descriptor, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                    guard unit >= 0 else { throw LintError("cannot open index unit \(name)") }
                    defer { close(unit) }
                    var content = SHA256()
                    while true {
                        let count = Darwin.read(unit, buffer.baseAddress, buffer.count)
                        guard count >= 0 else { throw LintError("cannot read index unit \(name)") }
                        guard count > 0 else { break }
                        content.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer.prefix(count)))
                    }
                    hash.update(data: Data(name.utf8))
                    hash.update(data: separator)
                    content.finalize().withUnsafeBytes { hash.update(bufferPointer: $0) }
                }
                return hash.finalize().description
            }
        }

        private static func unitURL(_ file: IndexedFile, index: String) -> URL {
            URL(fileURLWithPath: index).appending(path: "v5/units").appending(path: file.unit)
        }

        func checkSource(_ path: String, data: Data, roots: SourceRoots) throws {
            let key = roots.relative(path)
            guard SHA256.hash(data: data).description == sources[key] else {
                throw StaleIndexError("stale freshness receipt for \(key)")
            }
        }

        private static func modificationDate(_ url: URL) throws -> Date {
            guard let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else {
                throw LintError("missing modification time for \(url.path)")
            }
            return date
        }
    }

    /// Canonicalizes index paths and gives receipts and summaries checkout-relative keys.
    struct SourceRoots {
        let directories: [String]
        let files: [String]
        private let base: String
        private let directoryAliases: [(path: String, root: String)]
        private let fileAliases: [String: String]

        init(_ arguments: [String]) throws {
            guard !arguments.isEmpty else { throw LintError("expected at least one --source-root PATH") }
            let urls = arguments.map { URL(fileURLWithPath: $0).standardizedFileURL }
            let resolved = urls.map { $0.resolvingSymlinksInPath() }
            var directories: [String] = []
            var files: [String] = []
            for url in resolved {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                    throw LintError("source root does not exist: \(url.path)")
                }
                if isDirectory.boolValue {
                    directories.append(url.path)
                } else if url.pathExtension == "swift" {
                    files.append(url.path)
                } else {
                    throw LintError("expected a source directory or .swift file: \(url.path)")
                }
            }
            self.directories = directories
            self.files = files
            let first = resolved[0]
            base = files.contains(first.path) ? first.deletingLastPathComponent().path : first.path
            let aliases = zip(urls, resolved).flatMap { written, physical in
                [(written.path, physical.path), (physical.path, physical.path)]
            }
            let directoryPaths = Set(directories)
            directoryAliases = aliases.filter { directoryPaths.contains($0.1) }.sorted { $0.0.count > $1.0.count }
            fileAliases = Dictionary(aliases.filter { !directoryPaths.contains($0.1) },
                                     uniquingKeysWith: { first, _ in first })
        }

        func canonical(_ path: String) -> String? {
            if let file = fileAliases[path] {
                return file
            }
            guard let match = directoryAliases.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }) else {
                return nil
            }
            return match.root + path.dropFirst(match.path.count)
        }

        func local(_ path: String) -> Substring? {
            let root = directories.filter { path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
            return root.map { path.dropFirst($0.count + 1) }
        }

        func relative(_ path: String) -> String {
            if path.hasPrefix(base + "/") {
                return String(path.dropFirst(base.count + 1))
            }
            let parents = base.split(separator: "/")
            let pieces = path.split(separator: "/")
            let shared = zip(parents, pieces).prefix(while: { $0.0 == $0.1 }).count
            let upward = Array(repeating: ".."[...], count: parents.count - shared)
            return (upward + pieces.dropFirst(shared)).joined(separator: "/")
        }
    }
#endif
