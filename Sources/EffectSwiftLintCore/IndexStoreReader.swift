#if os(macOS)
    import CIndexStore
    import Darwin
    import Foundation

    struct LintError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) {
            self.description = description
        }
    }

    /// The index store or its receipt no longer proves the current sources.
    /// `effect-lint` exits 3 for it, and the runner then rebuilds every lane.
    struct StaleIndexError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) {
            self.description = description
        }
    }

    struct Roles: OptionSet, Hashable {
        let rawValue: UInt64
        static let accessorOf = Self(rawValue: 1 << 15)
        static let call = Self(rawValue: 1 << 5)
        static let calledBy = Self(rawValue: 1 << 13)
        static let childOf = Self(rawValue: 1 << 9)
        static let containedBy = Self(rawValue: 1 << 16)
        static let declaration = Self(rawValue: 1 << 0)
        static let definition = Self(rawValue: 1 << 1)
        static let dynamic = Self(rawValue: 1 << 6)
        static let extendedBy = Self(rawValue: 1 << 14)
        static let implicit = Self(rawValue: 1 << 8)
        static let overrideOf = Self(rawValue: 1 << 11)
        static let read = Self(rawValue: 1 << 3)
        static let receivedBy = Self(rawValue: 1 << 12)
        static let reference = Self(rawValue: 1 << 2)
        static let write = Self(rawValue: 1 << 4)
    }

    struct Symbol: Hashable {
        let kind: UInt32
        let name: String
        let properties: UInt64
        let usr: String
    }

    struct Relation: Hashable {
        let roles: Roles
        let symbol: Symbol
    }

    struct Coordinate: Hashable, Comparable, Codable {
        let column: Int
        let line: Int

        static func < (left: Self, right: Self) -> Bool {
            (left.line, left.column) < (right.line, right.column)
        }
    }

    struct Occurrence: Hashable {
        let coordinate: Coordinate
        let relations: [Relation]
        let roles: Roles
        let symbol: Symbol
    }

    struct IndexedFile {
        let module: String
        let occurrences: [Occurrence]
        let path: String
        let record: String
        let target: String
        let unit: String
    }

    final class IndexStoreReader {
        typealias Pointer = UnsafeMutableRawPointer
        typealias StringRef = indexstore_string_ref_t
        typealias GetRef = @convention(c) (Pointer) -> StringRef
        typealias GetPointer = @convention(c) (Pointer) -> Pointer
        typealias GetUInt32 = @convention(c) (Pointer) -> UInt32
        typealias GetUInt64 = @convention(c) (Pointer) -> UInt64
        typealias Dispose = @convention(c) (Pointer) -> Void
        typealias Create = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Pointer?>) -> Pointer?
        typealias ReaderCreate = @convention(c) (Pointer, UnsafePointer<CChar>, UnsafeMutablePointer<Pointer?>)
            -> Pointer?
        typealias Visit = @convention(c) (Pointer?, Pointer) -> Bool
        typealias Apply = @convention(c) (Pointer, Pointer?, Visit) -> Bool
        typealias VisitName = @convention(c) (Pointer?, StringRef) -> Bool
        typealias ApplySymbols = @convention(c) (Pointer, Bool, Pointer?, Visit) -> Bool
        typealias ApplyUnits = @convention(c) (Pointer, UInt32, Pointer?, VisitName) -> Bool
        typealias LineColumn = @convention(c) (Pointer, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>)
            -> Void

        final class Library: @unchecked Sendable {
            /// The handle is immutable and retained by every open store. The
            /// stores and their readers are independent within a batch.
            let handle: Pointer

            init(compiler: String) throws {
                let dylib = URL(fileURLWithPath: compiler)
                    .deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("lib/libIndexStore.dylib").path
                guard let handle = dlopen(dylib, RTLD_NOW | RTLD_LOCAL) else {
                    throw LintError("dlopen \(dylib): \(dlerror().map { String(cString: $0) } ?? "unknown error")")
                }
                self.handle = handle
            }

            deinit { dlclose(handle) }
        }

        private let indexLibrary: Library
        private let store: Pointer
        private let storeDispose: Dispose

        private var library: Pointer {
            indexLibrary.handle
        }

        init(library: Library, path: String) throws {
            indexLibrary = library
            let handle = library.handle
            storeDispose = try Self.bind(handle, "store_dispose")
            let create: Create = try Self.bind(handle, "store_create")
            var error: Pointer?
            guard let opened = create(path, &error) else { throw Self.readerError(handle, error, "open index \(path)") }
            store = opened
        }

        deinit { storeDispose(store) }

        private static func bind<T>(_ library: Pointer, _ suffix: String, as type: T.Type = T.self) throws -> T {
            guard let address = dlsym(library, "indexstore_" + suffix) else {
                throw LintError("missing IndexStore symbol indexstore_\(suffix)")
            }
            return unsafeBitCast(address, to: type)
        }

        static func findSwift() throws -> String {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            task.arguments = ["--find", "swift"]
            let pipe = Pipe()
            task.standardOutput = pipe
            try task.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0, let path = String(data: bytes, encoding: .utf8) else {
                throw LintError("xcrun --find swift failed")
            }
            return path.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private static func readerError(_ library: Pointer, _ error: Pointer?, _ operation: String) -> LintError {
            guard let error else { return LintError(operation) }
            let describe: (@convention(c) (Pointer) -> UnsafePointer<CChar>)? = try? bind(
                library,
                "error_get_description"
            )
            let dispose: Dispose? = try? bind(library, "error_dispose")
            defer { dispose?(error) }
            return LintError(operation + ": " + (describe.map { String(cString: $0(error)) } ?? "IndexStore error"))
        }

        private static func string(_ ref: StringRef) -> String {
            guard let data = ref.data else { return "" }
            return String(decoding: UnsafeRawBufferPointer(start: data, count: ref.length), as: UTF8.self)
        }

        func read(dumpUnits: Bool, loadOccurrences: Bool = true, modules: Set<String>, roots: SourceRoots,
                  unitNames: [String]?) throws -> [IndexedFile]
        {
            let units: ApplyUnits = try Self.bind(library, "store_units_apply_f")
            let unitCreate: ReaderCreate = try Self.bind(library, "unit_reader_create")
            let unitDispose: Dispose = try Self.bind(library, "unit_reader_dispose")
            let unitModule: GetRef = try Self.bind(library, "unit_reader_get_module_name")
            let unitTarget: GetRef = try Self.bind(library, "unit_reader_get_target")
            let unitMain: GetRef = try Self.bind(library, "unit_reader_get_main_file")
            let unitOutput: GetRef = try Self.bind(library, "unit_reader_get_output_file")
            let dependencies: Apply = try Self.bind(library, "unit_reader_dependencies_apply_f")
            let dependencyKind: GetUInt32 = try Self.bind(library, "unit_dependency_get_kind")
            let dependencyName: GetRef = try Self.bind(library, "unit_dependency_get_name")
            let dependencyFile: GetRef = try Self.bind(library, "unit_dependency_get_filepath")
            var records: [String: (module: String, name: String, target: String, unit: String)] = [:]
            var conflict: String?
            var notes: [String] = []
            var unitError: LintError?
            let consumeUnit: (String) -> Bool = { unitName in
                var error: Pointer?
                guard let reader = unitCreate(self.store, unitName, &error) else {
                    unitError = Self.readerError(self.library, error, "read unit \(unitName)")
                    return false
                }
                defer { unitDispose(reader) }
                let module = Self.string(unitModule(reader))
                guard modules.isEmpty || modules.contains(module) else { return true }
                let target = Self.string(unitTarget(reader))
                let main = Self.string(unitMain(reader))
                if dumpUnits, !main.isEmpty {
                    notes.append("unit \(module) \(target) main=\(main) output=\(Self.string(unitOutput(reader)))")
                }
                guard main.isEmpty || roots.canonical(main) != nil else {
                    if main.hasPrefix("/^src/") || main.hasPrefix("/^build/") {
                        // Cached compile jobs record remapped paths; lanes disable compiler caching.
                        conflict = "remapped index main file \(main); build the index without compiler caching"
                        return false
                    }
                    return true
                }
                return Self.apply(dependencies, reader) { dep in
                    guard dependencyKind(dep) == 2 else { return true }
                    let embedded = Self.string(dependencyFile(dep))
                    guard embedded.hasSuffix(".swift"), let path = roots.canonical(embedded),
                          main.isEmpty || roots.canonical(main) == path else { return true }
                    // SwiftPM retains units after source deletions. Coverage is
                    // validated against the current source inventory separately.
                    guard FileManager.default.fileExists(atPath: path) else { return true }
                    let name = Self.string(dependencyName(dep))
                    if let prior = records[path],
                       prior.name != name || prior.module != module || prior.target != target || prior.unit != unitName
                    {
                        conflict = "conflicting records or module/target variants for \(path): \(prior.name), \(name)"
                        return false
                    }
                    records[path] = (module, name, target, unitName)
                    return true
                }
            }
            let completed: Bool
            if let unitNames {
                completed = unitNames.allSatisfy(consumeUnit)
            } else {
                let callback = NameCallback { consumeUnit(Self.string($0)) }
                completed = withExtendedLifetime(callback) {
                    units(store, 0, Unmanaged.passUnretained(callback).toOpaque()) { context, name in
                        Unmanaged<NameCallback>.fromOpaque(context!).takeUnretainedValue().body(name)
                    }
                }
            }
            if let unitError {
                throw unitError
            }
            if let conflict {
                throw StaleIndexError(conflict)
            }
            guard completed else { throw LintError("unit enumeration failed") }
            for note in notes.sorted() {
                print(note)
            }
            return try records.sorted { $0.key < $1.key }.map { path, record in
                try IndexedFile(
                    module: record.module,
                    occurrences: loadOccurrences ? readRecord(record.name) : [],
                    path: path,
                    record: record.name,
                    target: record.target,
                    unit: record.unit
                )
            }
        }

        private func readRecord(_ name: String) throws -> [Occurrence] {
            let create: ReaderCreate = try Self.bind(library, "record_reader_create")
            let dispose: Dispose = try Self.bind(library, "record_reader_dispose")
            let occurrences: Apply = try Self.bind(library, "record_reader_occurrences_apply_f")
            let occurrenceRoles: GetUInt64 = try Self.bind(library, "occurrence_get_roles")
            let occurrenceSymbol: GetPointer = try Self.bind(library, "occurrence_get_symbol")
            let lineColumn: LineColumn = try Self.bind(library, "occurrence_get_line_col")
            let relations: Apply = try Self.bind(library, "occurrence_relations_apply_f")
            let relationRoles: GetUInt64 = try Self.bind(library, "symbol_relation_get_roles")
            let relationSymbol: GetPointer = try Self.bind(library, "symbol_relation_get_symbol")
            let symbolName: GetRef = try Self.bind(library, "symbol_get_name")
            let symbolUSR: GetRef = try Self.bind(library, "symbol_get_usr")
            let symbolKind: GetUInt32 = try Self.bind(library, "symbol_get_kind")
            let symbolProperties: GetUInt64 = try Self.bind(library, "symbol_get_properties")
            var error: Pointer?
            guard let reader = create(store, name, &error) else { throw Self.readerError(
                library,
                error,
                "read record \(name)"
            ) }
            defer { dispose(reader) }
            var result: [Occurrence] = []
            var symbols: [Pointer: Symbol] = [:]
            func symbol(_ pointer: Pointer) -> Symbol {
                if let cached = symbols[pointer] {
                    return cached
                }
                let value = Symbol(kind: symbolKind(pointer), name: Self.string(symbolName(pointer)),
                                   properties: symbolProperties(pointer), usr: Self.string(symbolUSR(pointer)))
                symbols[pointer] = value
                return value
            }
            let completed = Self.apply(occurrences, reader) { occurrence in
                var line: UInt32 = 0
                var column: UInt32 = 0
                lineColumn(occurrence, &line, &column)
                var related: [Relation] = []
                let completedRelations = Self.apply(relations, occurrence) { relation in
                    related.append(Relation(
                        roles: Roles(rawValue: relationRoles(relation)),
                        symbol: symbol(relationSymbol(relation))
                    ))
                    return true
                }
                result.append(Occurrence(
                    coordinate: Coordinate(column: Int(column), line: Int(line)),
                    relations: related,
                    roles: Roles(rawValue: occurrenceRoles(occurrence)),
                    symbol: symbol(occurrenceSymbol(occurrence))
                ))
                return completedRelations
            }
            if !completed {
                // A conditional-compilation file can have a valid record with no
                // occurrence block. Check the independently decoded symbol table
                // before accepting an empty enumeration.
                let symbols: ApplySymbols = try Self.bind(library, "record_reader_symbols_apply_f")
                let empty = symbols(reader, true, nil) { _, _ in false }
                guard result.isEmpty, empty else {
                    throw LintError("occurrence enumeration failed for \(name)")
                }
            }
            return result
        }

        private final class NameCallback {
            let body: (StringRef) -> Bool
            init(_ body: @escaping (StringRef) -> Bool) {
                self.body = body
            }
        }

        private final class Callback {
            let body: (Pointer) -> Bool
            init(_ body: @escaping (Pointer) -> Bool) {
                self.body = body
            }
        }

        private static func apply(_ function: Apply, _ pointer: Pointer, _ body: @escaping (Pointer) -> Bool) -> Bool {
            let callback = Callback(body)
            return withExtendedLifetime(callback) {
                function(pointer, Unmanaged.passUnretained(callback).toOpaque()) { context, item in
                    Unmanaged<Callback>.fromOpaque(context!).takeUnretainedValue().body(item)
                }
            }
        }
    }
#endif
