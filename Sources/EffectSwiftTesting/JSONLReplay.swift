import EffectSwift
import Foundation

/// Reads one timestamped input per line. The first input is delivered at the replay clock's current time.
public enum JSONLReplay {
    public struct Entry<Input: Decodable>: Decodable {
        public let input: Input
        public let time: Double
    }

    public static func decode<Input: Decodable>(_ source: String, as _: Input.Type) throws -> [Entry<Input>] {
        let decoder = JSONDecoder()
        var lastTime: Double?
        return try source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated()
            .compactMap { index, line in
                guard !line.allSatisfy(\.isWhitespace) else { return nil }
                let entry = try decoder.decode(Entry<Input>.self, from: Data(line.utf8))
                guard entry.time.isFinite,
                      lastTime.map({ $0 <= entry.time && entry.time - $0 < Double(Int64.max) }) ?? true
                else {
                    throw DecodingError.dataCorrupted(.init(
                        codingPath: [],
                        debugDescription: "Replay timestamps must be finite, nondecreasing, and within Duration range at line \(index + 1)."
                    ))
                }
                lastTime = entry.time
                return entry
            }
    }

    public static func load<Input: Decodable>(_ url: URL, as type: Input.Type) throws -> [Entry<Input>] {
        try decode(String(contentsOf: url, encoding: .utf8), as: type)
    }
}

public extension TestPipe {
    /// Replays typed inputs, settling work at each timestamp. The callback maps each fixture input to a pipe send.
    func replay<Input: Decodable>(
        _ entries: [JSONLReplay.Entry<Input>],
        clock: TestClock,
        send: @MainActor (Input, TestPipe<Pipe>) async -> Void
    ) async {
        var time = entries.first?.time
        for entry in entries {
            clock.advance(by: .seconds(entry.time - (time ?? entry.time)))
            await settle()
            await send(entry.input, self)
            time = entry.time
        }
    }
}
