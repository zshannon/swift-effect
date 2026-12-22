#if os(macOS)
    import Foundation

    struct Diagnostic: Hashable, Codable {
        let chain: [String]
        let column: Int
        let file: String
        let line: Int
        let message: String
        let rule: String
        let severity = "error"

        init(_ rule: String, _ message: String, at site: Site, chain: [String] = []) {
            file = site.file
            line = site.coordinate.line
            column = site.coordinate.column
            self.rule = rule
            self.message = message
            self.chain = chain
        }

        enum CodingKeys: CodingKey { case chain, column, file, line, message, rule, severity }

        var xcode: String {
            let path = chain.isEmpty ? "" : " [" + chain.joined(separator: " → ") + "]"
            return "\(file):\(line):\(column): \(severity): \(message)\(path) [\(rule)]"
        }
    }

    /// Exact USRs of external declarations proven pure outside the analyzed sources.
    struct RulesConfig: Decodable {
        var allowPureUSRs: Set<String> = []

        init() {}

        init(from decoder: Decoder) throws {
            allowPureUSRs = try decoder.container(keyedBy: CodingKeys.self)
                .decodeIfPresent(Set<String>.self, forKey: .allowPureUSRs) ?? []
        }

        enum CodingKeys: CodingKey { case allowPureUSRs }
    }
#endif
