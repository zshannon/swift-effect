#if os(macOS)
    import ArgumentParser
    import Darwin
    import EffectSwiftLintCore
    import Foundation

    @main
    struct EffectLint: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "effect-lint")

        @Option(name: .long) var config: String?
        @Flag(name: .long) var dumpIndex = false
        @Option(name: .long) var format = "xcode"
        @Option(name: .long) var indexStore: String
        @Option(name: .customLong("module")) var modules: [String] = []
        @Option(name: .long) var receipt: String?
        @Option(name: .long, help: "Capture the sources before a lane build, or seal them against its index after it.")
        var receiptMode: EffectLintInvocation.ReceiptMode?
        @Option(
            name: .customLong("source-root"),
            help: "Package directory or Swift file to analyze. Repeat to combine sources."
        )
        var sourceRoots: [String] = []
        @Flag(name: .long) var stats = false
        @Option(name: .long) var summaries: String?
        @Option(name: .long) var swift: String?
        @Option(name: .long) var verifySummaries: String?

        static func main() {
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--batch" {
                do {
                    let arguments = try JSONDecoder().decode([[String]].self, from: Data(CommandLine.arguments[2].utf8))
                    try Darwin.exit(EffectLintInvocation.runBatch(arguments.map { try parse($0).invocation }))
                } catch {
                    EffectLintInvocation.report("effect-lint: \(fullMessage(for: error))")
                    Darwin.exit(2)
                }
            }
            do {
                var command = try parseAsRoot()
                try command.run()
            } catch {
                if exitCode(for: error) == .success {
                    exit(withError: error)
                }
                EffectLintInvocation.report(fullMessage(for: error))
                Darwin.exit(2)
            }
        }

        private var invocation: EffectLintInvocation {
            var invocation = EffectLintInvocation()
            invocation.config = config
            invocation.dumpIndex = dumpIndex
            invocation.format = format
            invocation.indexStore = indexStore
            invocation.modules = modules
            invocation.receipt = receipt
            invocation.receiptMode = receiptMode
            invocation.sourceRoots = sourceRoots
            invocation.stats = stats
            invocation.summaries = summaries
            invocation.swift = swift
            invocation.verifySummaries = verifySummaries
            return invocation
        }

        mutating func run() throws {
            do {
                try Darwin.exit(invocation.run())
            } catch {
                EffectLintInvocation.report("effect-lint: \(error)")
                Darwin.exit(EffectLintInvocation.status(for: error))
            }
        }
    }

    extension EffectLintInvocation.ReceiptMode: ExpressibleByArgument {}
#else
    import Foundation

    @main
    enum EffectLint {
        static func main() {
            FileHandle.standardError.write(Data("effect-lint requires macOS.\n".utf8))
            exit(2)
        }
    }
#endif
