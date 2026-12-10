import Foundation

/// Collab link parser: a string-level port of `parseCollabLink` (spec 1.3) that follows the
/// WHATWG URL rules the TypeScript relies on (lowercase scheme/host, default ports dropped,
/// fragment = everything after the first `#`).
enum CollabLinks {
    static let defaultRelay = "wss://my.omp.sh"

    private static let keyBytes = 32
    private static let tokenBytes = 16
    private static let viewSecretChars = 43
    private static let fullSecretChars = 64

    static let errEmpty = "Paste or scan an oms collab link"
    static let errNotALink = "Not an oms collab link"
    static let errMissingSecret = "The link is missing its secret key"
    static let errSecretChars = "The link's secret key is not valid base64url"
    static let errSecretLength = "Secret has the wrong length"
    static let errSchemePrefix = "Unsupported link scheme: "

    private static let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "«": "»"]
    private static let httpSchemes: Set<String> = ["http", "https"]

    /// - Throws: `InvalidCollabLinkError` with a short user-readable message.
    static func parse(_ input: String) throws -> CollabLink {
        let text = unwrapJoinCommand(input.ktTrimmed)
        if text.isEmpty { throw InvalidCollabLinkError(errEmpty) }
        switch parseLink(text) {
        case .ok(let roomUrl, let roomId, let key, let writeToken):
            return CollabLink(roomUrl: roomUrl, roomId: roomId, key: key, writeToken: writeToken, raw: text)
        case .err(let message):
            throw InvalidCollabLinkError(message)
        }
    }

    // MARK: Character classes

    private static func isB64(_ c: Character) -> Bool {
        guard c.isASCII, let ascii = c.asciiValue else { return false }
        return (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x61 && ascii <= 0x7A) || (ascii >= 0x30 && ascii <= 0x39)
            || c == "_" || c == "-"
    }

    private static func isB64(_ s: Substring) -> Bool { !s.isEmpty && s.allSatisfy(isB64) }

    private static func isRoomId(_ s: Substring) -> Bool { s.count >= 10 && s.count <= 64 && isB64(s) }

    /// Java regex `\s`.
    private static func isRegexSpace(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\u{0B}" || c == "\u{0C}" || c == "\r" || c == "\r\n"
    }

    /// Java regex `.` without DOTALL: anything but a line terminator.
    private static func isLineTerminator(_ c: Character) -> Bool {
        c == "\n" || c == "\r" || c == "\r\n" || c == "\u{85}" || c == "\u{2028}" || c == "\u{2029}"
    }

    // MARK: Join command

    /// `/collab` prints `oms join "<link>"` for custom relays (spec 1.5); accept it pasted verbatim.
    /// Matches `^oms\s+join(?:\s+(.*))?$` (case-insensitive, dot matches all).
    private static func unwrapJoinCommand(_ text: String) -> String {
        var rest = Substring(text)
        guard rest.prefix(3).lowercased() == "oms" else { return text }
        rest = rest.dropFirst(3)
        guard let first = rest.first, isRegexSpace(first) else { return text }
        rest = rest.drop(while: isRegexSpace)
        guard rest.prefix(4).lowercased() == "join" else { return text }
        rest = rest.dropFirst(4)
        if let next = rest.first, !isRegexSpace(next) { return text }
        let arg = String(rest.drop(while: isRegexSpace)).ktTrimmed
        guard let open = arg.first, let close = quotes[open] else { return arg }
        let body = arg.dropFirst()
        if let end = body.firstIndex(of: close) {
            return String(body[..<end]).ktTrimmed
        }
        return String(body).ktTrimmed
    }

    // MARK: Parsing

    private enum Result {
        case ok(roomUrl: String, roomId: String, key: Data, writeToken: Data?)
        case err(String)
    }

    /// `^(.*)/r/([A-Za-z0-9_-]{10,64})(?:\.([A-Za-z0-9_-]+))?$` → (prefix, roomId, secret or "").
    private static func matchRoomPath(_ path: String) -> (prefix: String, roomId: String, secret: String)? {
        let chars = Array(path)
        guard chars.count >= 3 else { return nil }
        // Greedy prefix: try the last "/r/" first.
        var start = chars.count - 3
        while start >= 0 {
            defer { start -= 1 }
            guard chars[start] == "/", chars[start + 1] == "r", chars[start + 2] == "/" else { continue }
            let prefix = chars[..<start]
            if prefix.contains(where: isLineTerminator) { continue }
            let tail = String(chars[(start + 3)...])
            let parts = tail.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            let roomId = parts[0]
            guard isRoomId(roomId) else { continue }
            if parts.count == 2 {
                guard isB64(parts[1]) else { continue }
                return (String(prefix), String(roomId), String(parts[1]))
            }
            return (String(prefix), String(roomId), "")
        }
        return nil
    }

    /// `^([A-Za-z0-9_-]{10,64})[#.]([A-Za-z0-9_-]+)$`.
    private static func matchBare(_ text: String) -> (String, String)? {
        guard let sep = text.firstIndex(where: { $0 == "#" || $0 == "." }) else { return nil }
        let id = text[..<sep]
        let secret = text[text.index(after: sep)...]
        guard isRoomId(id), isB64(secret) else { return nil }
        return (String(id), String(secret))
    }

    /// `^[A-Za-z][A-Za-z0-9+.-]*://`.
    private static func hasScheme(_ text: String) -> Bool {
        guard let first = text.first, first.isASCII, first.isLetter else { return false }
        for c in text.dropFirst() {
            if c == ":" { return text.dropFirst().drop(while: { $0 != ":" }).hasPrefix("://") }
            guard c.isASCII, c.isLetter || c.isNumber || c == "+" || c == "." || c == "-" else { return false }
        }
        return false
    }

    private static func parseLink(_ link: String) -> Result {
        var text = link.ktTrimmed.replacingOccurrences(of: "%23", with: "#")
        if let (roomId, secret) = matchBare(text) {
            text = "\(defaultRelay)/r/\(roomId).\(secret)"
        } else if !hasScheme(text) {
            text = "wss://\(text)"
        }
        guard let url = SimpleUrl.parse(text) else { return .err(errNotALink) }
        let fragment = url.fragment ?? ""
        var fragmentError: Result?
        if httpSchemes.contains(url.scheme) && !fragment.isEmpty {
            let inner = parseLink(fragment)
            if case .ok = inner { return inner }
            fragmentError = inner
        }
        let match = matchRoomPath(url.path)
        guard let base = relayBase(url, prefix: match?.prefix ?? "") else {
            return .err(errSchemePrefix + url.scheme)
        }
        guard let match else {
            if !fragment.isEmpty && !httpSchemes.contains(url.scheme) { return parseLink(fragment) }
            // A browser link's fragment is the real payload; its error is the more precise one.
            return fragmentError ?? .err(errNotALink)
        }
        let roomId = match.roomId
        let secretText = match.secret.isEmpty ? fragment : match.secret
        if secretText.isEmpty { return .err(errMissingSecret) }
        if !isB64(Substring(secretText)) { return .err(errSecretChars) }
        let length = secretText.utf16.count
        if length != viewSecretChars && length != fullSecretChars { return .err(errSecretLength) }
        guard let secret = try? Base64Url.decode(secretText), secret.count == keyBytes || secret.count == keyBytes + tokenBytes else {
            return .err(errSecretLength)
        }
        let bytes = [UInt8](secret)
        return .ok(
            roomUrl: "\(base)/r/\(roomId)",
            roomId: roomId,
            key: Data(bytes[0..<keyBytes]),
            writeToken: bytes.count > keyBytes ? Data(bytes[keyBytes..<(keyBytes + tokenBytes)]) : nil
        )
    }

    /// `normalizeRelayBaseUrl`: ws(s) scheme, host, non-default port, prefix without trailing slashes.
    private static func relayBase(_ url: SimpleUrl, prefix: String) -> String? {
        let wsScheme: String
        switch url.scheme {
        case "wss", "https": wsScheme = "wss"
        case "ws", "http": wsScheme = "ws"
        default: return nil
        }
        let port = url.port.map { ":\($0)" } ?? ""
        var trimmed = Substring(prefix)
        while trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        return "\(wsScheme)://\(url.host)\(port)\(trimmed)"
    }

    /// The subset of a WHATWG URL the parser needs. `port` is nil when absent or the scheme default.
    private struct SimpleUrl {
        let scheme: String
        let host: String
        let port: Int?
        let path: String
        let fragment: String?

        private static let defaultPorts = ["http": 80, "https": 443, "ws": 80, "wss": 443, "ftp": 21]

        static func parse(_ text: String) -> SimpleUrl? {
            guard let schemeRange = text.range(of: "://"), schemeRange.lowerBound > text.startIndex else { return nil }
            let scheme = String(text[..<schemeRange.lowerBound]).lowercased()
            let rest = text[schemeRange.upperBound...]
            let fragment: String?
            let beforeHash: Substring
            if let hash = rest.firstIndex(of: "#") {
                fragment = String(rest[rest.index(after: hash)...])
                beforeHash = rest[..<hash]
            } else {
                fragment = nil
                beforeHash = rest
            }
            let beforeQuery = beforeHash.firstIndex(of: "?").map { beforeHash[..<$0] } ?? beforeHash
            let authority: Substring
            let path: String
            if let slash = beforeQuery.firstIndex(of: "/") {
                authority = beforeQuery[..<slash]
                path = String(beforeQuery[slash...])
            } else {
                authority = beforeQuery
                path = "/"
            }
            let hostPort = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
            guard let (rawHost, rawPort) = splitHostPort(hostPort) else { return nil }
            guard let host = HostCanonicalizer.canonicalHost(rawHost) else { return nil }
            var port: Int?
            if let rawPort, !rawPort.isEmpty {
                guard rawPort.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(rawPort), value >= 0, value <= 65535 else {
                    return nil
                }
                port = value
            }
            if let value = port, value == defaultPorts[scheme] { port = nil }
            return SimpleUrl(scheme: scheme, host: host, port: port, path: path, fragment: fragment)
        }

        private static func splitHostPort(_ hostPort: Substring) -> (String, String?)? {
            if hostPort.hasPrefix("[") {
                guard let close = hostPort.firstIndex(of: "]") else { return nil }
                let after = hostPort[hostPort.index(after: close)...]
                if !after.isEmpty && !after.hasPrefix(":") { return nil }
                return (String(hostPort[...close]), after.isEmpty ? nil : String(after.dropFirst()))
            }
            if let colon = hostPort.lastIndex(of: ":") {
                return (String(hostPort[..<colon]), String(hostPort[hostPort.index(after: colon)...]))
            }
            return (String(hostPort), nil)
        }
    }
}

/// Host canonicalization in place of OkHttp's `HttpUrl.host`: lowercase, IDNA (punycode), IPv6
/// canonical form (kept bracketed), and hostname validation. Nil when invalid.
enum HostCanonicalizer {
    static func canonicalHost(_ raw: String) -> String? {
        if raw.isEmpty { return nil }
        if raw.hasPrefix("[") {
            guard raw.hasSuffix("]"), raw.count >= 2 else { return nil }
            guard let canonical = ipv6(String(raw.dropFirst().dropLast())) else { return nil }
            return "[\(canonical)]"
        }
        if raw.contains(":") { return nil }
        guard let ascii = idnToAscii(raw) else { return nil }
        return ascii
    }

    private static let forbidden: Set<Character> = [" ", "#", "%", "/", ":", "?", "@", "[", "\\", "]"]

    /// UTS 46-lite: NFC + lowercase, then punycode for non-ASCII labels; validates characters and lengths.
    static func idnToAscii(_ host: String) -> String? {
        let mapped = host.precomposedStringWithCanonicalMapping.lowercased()
        // IDNA label separators: full stop and its ideographic/fullwidth variants.
        let normalized = mapped.map { c -> Character in ["\u{3002}", "\u{FF0E}", "\u{FF61}"].contains(c) ? "." : c }
        let labels = String(normalized).split(separator: ".", omittingEmptySubsequences: false)
        var out: [String] = []
        for (index, label) in labels.enumerated() {
            if label.isEmpty {
                // A single trailing dot is allowed (`example.com.`); empty inner labels are not.
                if index == labels.count - 1 && index > 0 { out.append(""); continue }
                return nil
            }
            if label.unicodeScalars.allSatisfy({ $0.isASCII }) {
                out.append(String(label))
            } else {
                guard let encoded = Punycode.encode(String(label)) else { return nil }
                out.append("xn--" + encoded)
            }
        }
        let result = out.joined(separator: ".")
        guard !result.isEmpty, result.utf8.count <= 253 else { return nil }
        for label in out where label.utf8.count > 63 { return nil }
        for scalar in result.unicodeScalars {
            if scalar.value <= 0x1F || scalar.value >= 0x7F { return nil }
            if forbidden.contains(Character(scalar)) { return nil }
        }
        return result
    }

    /// RFC 5952 canonical text of an IPv6 address (lowercase, longest zero run compressed), or nil.
    static func ipv6(_ text: String) -> String? {
        var groups: [UInt16] = []
        var compressAt: Int?
        var rest = Substring(text.lowercased())
        if rest.hasPrefix("::") {
            compressAt = 0
            rest = rest.dropFirst(2)
        } else if rest.hasPrefix(":") {
            return nil
        }
        while !rest.isEmpty {
            if groups.count >= 8 { return nil }
            // An embedded IPv4 tail.
            if let colon = rest.firstIndex(of: ":") {
                let part = rest[..<colon]
                guard let value = hexGroup(part) else { return nil }
                groups.append(value)
                rest = rest[rest.index(after: colon)...]
                if rest.hasPrefix(":") {
                    guard compressAt == nil else { return nil }
                    compressAt = groups.count
                    rest = rest.dropFirst()
                } else if rest.isEmpty {
                    return nil
                }
            } else if rest.contains(".") {
                guard let v4 = ipv4(rest), groups.count <= 6 else { return nil }
                groups.append(UInt16(v4 >> 16))
                groups.append(UInt16(v4 & 0xFFFF))
                rest = ""
            } else {
                guard let value = hexGroup(rest) else { return nil }
                groups.append(value)
                rest = ""
            }
        }
        if let at = compressAt {
            guard groups.count < 8 else { return nil }
            groups.insert(contentsOf: [UInt16](repeating: 0, count: 8 - groups.count), at: at)
        }
        guard groups.count == 8 else { return nil }
        // Longest run of at least two zero groups.
        var bestStart = -1
        var bestLength = 0
        var i = 0
        while i < 8 {
            if groups[i] == 0 {
                var j = i
                while j < 8 && groups[j] == 0 { j += 1 }
                if j - i > bestLength && j - i >= 2 {
                    bestStart = i
                    bestLength = j - i
                }
                i = j
            } else {
                i += 1
            }
        }
        var out = ""
        i = 0
        while i < 8 {
            if i == bestStart {
                out += "::"
                i += bestLength
                continue
            }
            if !out.isEmpty && !out.hasSuffix(":") { out += ":" }
            out += String(groups[i], radix: 16)
            i += 1
        }
        return out
    }

    private static func hexGroup(_ text: Substring) -> UInt16? {
        guard !text.isEmpty, text.count <= 4, text.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        return UInt16(text, radix: 16)
    }

    private static func ipv4(_ text: Substring) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }), let byte = UInt32(part), byte <= 255 else {
                return nil
            }
            if part.count > 1 && part.hasPrefix("0") { return nil }
            value = value << 8 | byte
        }
        return value
    }
}

/// RFC 3492 punycode encoder (labels only, no `xn--` prefix).
enum Punycode {
    private static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

    static func encode(_ input: String) -> String? {
        let scalars = input.unicodeScalars.map { Int($0.value) }
        var output = scalars.filter { $0 < 0x80 }.map { Character(Unicode.Scalar(UInt8($0))) }
        let basicCount = output.count
        var handled = basicCount
        if basicCount > 0 { output.append("-") }
        var n = initialN
        var delta = 0
        var bias = initialBias
        while handled < scalars.count {
            guard let m = scalars.filter({ $0 >= n }).min() else { return nil }
            let (product, overflow) = (m - n).multipliedReportingOverflow(by: handled + 1)
            guard !overflow else { return nil }
            delta += product
            n = m
            for c in scalars {
                if c < n { delta += 1 }
                if c == n {
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adapt(delta, numPoints: handled + 1, firstTime: handled == basicCount)
                    delta = 0
                    handled += 1
                }
            }
            delta += 1
            n += 1
        }
        return String(output)
    }

    private static func digit(_ d: Int) -> Character {
        Character(Unicode.Scalar(UInt8(d < 26 ? d + 97 : d + 22)))
    }

    private static func adapt(_ delta: Int, numPoints: Int, firstTime: Bool) -> Int {
        var delta = firstTime ? delta / damp : delta / 2
        delta += delta / numPoints
        var k = 0
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }
}
