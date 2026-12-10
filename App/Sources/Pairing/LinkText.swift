import Foundation
import OmsProtocol

/// Finds a collab link in free text (a paste, an opened URL, a scanned QR). Port of LinkText.kt.
enum LinkText {
    private static let wrappers: Set<Character> = ["\"", "'", "`", "<", ">", "(", ")", "[", "]", "“", "”", "‘", "’"]

    /**
     * Parses the whole trimmed text; failing that, the first whitespace-separated token that parses
     * (with quotes/brackets stripped, so `oms join "<link>"` and "join me: <link>" both work).
     *
     * - Throws: the whole-text parse error (usually an `InvalidCollabLinkError`) when nothing parses.
     */
    static func extract(_ text: String) throws -> CollabLink {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let wholeError: Error
        do {
            return try CollabSessions.parseLink(trimmed)
        } catch {
            wholeError = error
        }
        for token in trimmed.split(whereSeparator: { $0.isWhitespace }) {
            let candidate = strip(Substring(token))
            if candidate.isEmpty || candidate == trimmed { continue }
            if let link = try? CollabSessions.parseLink(candidate) { return link }
        }
        throw wholeError
    }

    private static func strip(_ token: Substring) -> String {
        var s = token
        while let first = s.first, wrappers.contains(first) { s = s.dropFirst() }
        while let last = s.last, wrappers.contains(last) { s = s.dropLast() }
        return String(s)
    }
}
