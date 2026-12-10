import Foundation
import XCTest
@testable import OmsProtocol

/// Fixtures shared with `collab-vectors.txt`: key 00..1f, token a0..af, roomId bytes 10..1f.
enum Fixtures {
    static let key = Data((0..<32).map { UInt8($0) })
    static let token = Data((0..<16).map { UInt8(0xa0 + $0) })
    static let roomId = "EBESExQVFhcYGRobHB0eHw"

    static func link(roomUrl: String = "wss://relay.test/r/\(roomId)", writable: Bool = true) -> CollabLink {
        CollabLink(roomUrl: roomUrl, roomId: roomId, key: key, writeToken: writable ? token : nil, raw: "fixture")
    }

    static func json(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> JSONObject {
        guard let object = JSON.parseObject(text) else {
            XCTFail("not a JSON object: \(text)", file: file, line: line)
            return JSONObject()
        }
        return object
    }

    static func hex(_ text: String) -> Data {
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            bytes.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return Data(bytes)
    }
}

/// The `collab-vectors.txt` file generated from the TypeScript implementation.
enum Vectors {
    static let text: String = {
        guard let url = Bundle.module.url(forResource: "collab-vectors", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            fatalError("collab-vectors.txt missing")
        }
        return text
    }()

    static func section(_ title: String) -> String {
        let marker = "## \(title)\n"
        guard let start = text.range(of: marker) else { return "" }
        let rest = text[start.upperBound...]
        if let end = rest.range(of: "\n## ") { return String(rest[..<end.lowerBound]) }
        return String(rest)
    }

    struct LinkCase {
        let input: String
        let fields: [String: String]
    }

    static let links: [LinkCase] = {
        var cases: [LinkCase] = []
        var input: String?
        var fields: [String: String] = [:]
        for line in section("Parsed links (parseCollabLink)").components(separatedBy: "\n") {
            if line.hasPrefix("input : \"") {
                if let input { cases.append(LinkCase(input: input, fields: fields)) }
                let afterQuote = line[line.index(after: line.firstIndex(of: "\"")!)...]
                input = String(afterQuote[..<afterQuote.lastIndex(of: "\"")!])
                fields = [:]
            } else if let first = line.first, first == " " || first == "\t" {
                // ^\s+(\w+)\s*: (.*)$
                let body = line.drop { $0 == " " || $0 == "\t" }
                let name = body.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                guard !name.isEmpty else { continue }
                let rest = body.dropFirst(name.count).drop { $0 == " " || $0 == "\t" }
                guard rest.hasPrefix(": ") else { continue }
                fields[String(name)] = String(rest.dropFirst(2))
            }
        }
        if let input { cases.append(LinkCase(input: input, fields: fields)) }
        return cases
    }()

    struct SealCase {
        let name: String
        let plaintext: String
        let sealed: Data
        let envelope: Data
    }

    static let seals: [SealCase] = {
        ("\n" + section("AES-256-GCM seal vectors (no AAD, 12B IV, 16B tag appended)"))
            .components(separatedBy: "\n### ")
            .dropFirst()
            .map { block in
                let lines = block.components(separatedBy: "\n")
                func field(_ prefix: String) -> String {
                    let line = lines.first { $0.hasPrefix(prefix) }!
                    return String(line[line.range(of: ": ")!.upperBound...])
                }
                func hexField(_ prefix: String) -> Data {
                    Fixtures.hex(String(field(prefix).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)[0]))
                }
                return SealCase(
                    name: lines[0],
                    plaintext: field("plaintext (UTF-8)"),
                    sealed: hexField("sealed hex"),
                    envelope: hexField("envelope hex")
                )
            }
    }()

    static func streamLine(_ name: String) -> JSONObject {
        let line = section("applyCollabStream vector").components(separatedBy: "\n").first { $0.hasPrefix(name) }!
        return Fixtures.json(String(line[line.range(of: ": ")!.upperBound...]))
    }
}

final class RecordingEffects: SessionEffects {
    var sent: [JSONObject] = []
    var signals: [SessionSignal] = []
    var timers: [SessionTimer: Int64] = [:]
    var didShutdown = false
    var reconnects = 0

    func send(_ frame: JSONObject) { sent.append(frame) }

    func signal(_ signal: SessionSignal) { signals.append(signal) }

    func schedule(_ timer: SessionTimer, token: Int64, delayMs: Int64) { timers[timer] = token }

    func cancel(_ timer: SessionTimer) { timers[timer] = nil }

    func shutdown() { didShutdown = true }

    func reconnect() { reconnects += 1 }
}
