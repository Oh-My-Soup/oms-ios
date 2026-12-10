import Foundation

/*
 * Text formatting shared by every screen (port of Format.kt). Pure functions, no SwiftUI.
 */

private let homePrefix = try! NSRegularExpression(pattern: #"^(/home/[^/]+|/Users/[^/]+|/root)(?=/|$)"#)

/// `~`-relative path, cut to the last two segments when longer than `maxLen`.
func shortenPath(_ path: String, maxLen: Int = 30) -> String {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    let p = homePrefix.stringByReplacingMatches(
        in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed), withTemplate: "~"
    )
    if p.count <= maxLen { return p }
    let sep: Character = p.contains("/") ? "/" : "\\"
    let parts = p.split(separator: sep).map(String.init)
    if parts.count <= 2 { return "…" + String(p.suffix(maxLen - 1)) }
    let tail = parts.suffix(2).joined(separator: String(sep))
    return tail.count + 2 > maxLen ? "…\(sep)\(parts.last!)" : "…\(sep)\(tail)"
}

func formatTokens(_ n: Int64) -> String {
    switch n {
    case ..<1_000: return String(n)
    case ..<10_000: return String(format: "%.1fk", Double(n) / 1_000)
    case ..<1_000_000: return "\(n / 1_000)k"
    default: return String(format: "%.1fM", Double(n) / 1_000_000)
    }
}

func formatCost(_ cost: Double) -> String {
    if cost <= 0 { return "$0" }
    if cost < 0.01 { return "<$0.01" }
    return String(format: "$%.2f", cost)
}

func formatDuration(_ ms: Int64) -> String {
    let s = max(ms / 1000, 0)
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m \(s % 60)s" }
    return "\(s / 3600)h \((s % 3600) / 60)m"
}

/// Current time in epoch milliseconds (the unit the protocol uses).
func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

private let dateFormat: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US")
    f.dateFormat = "MMM d"
    return f
}()

/// "just now", "5 min ago", "3 h ago", "yesterday", "4 days ago", or a date.
func relativeTime(_ epochMs: Int64, now: Int64 = nowMs()) -> String {
    let diff = max(now - epochMs, 0)
    let min = diff / 60_000
    let hours = min / 60
    let days = hours / 24
    if min < 1 { return "just now" }
    if min < 60 { return "\(min) min ago" }
    if hours < 24 { return "\(hours) h ago" }
    if days < 2 { return "yesterday" }
    if days < 7 { return "\(days) days ago" }
    return dateFormat.string(from: Date(timeIntervalSince1970: Double(epochMs) / 1000))
}

func pluralize(_ n: Int, _ one: String, _ many: String? = nil) -> String {
    "\(n) \(n == 1 ? one : (many ?? one + "s"))"
}

/// SF Symbol for a tool card, chosen by tool name.
func toolIcon(_ name: String) -> String {
    let n = name.lowercased()
    func has(_ s: String) -> Bool { n.contains(s) }
    if has("web") || has("fetch") || has("browser") || has("url") { return "globe" }
    if n == "ask" || n.hasSuffix("__ask") || has("question") { return "questionmark.circle" }
    if has("todo") || has("checklist") || has("plan") { return "checklist" }
    if has("task") || has("agent") { return "point.3.connected.trianglepath.dotted" }
    if has("bash") || has("shell") || has("exec") || has("terminal") || has("python") || n == "run" || has("command") {
        return "terminal"
    }
    if has("edit") || has("write") || has("patch") || has("replace") || has("create") { return "square.and.pencil" }
    if has("grep") || has("glob") || has("search") || has("find") || n == "ls" || has("list") { return "doc.text.magnifyingglass" }
    if has("read") || has("view") || has("cat") || has("file") { return "doc.text" }
    return "wrench.and.screwdriver"
}

private let ansiEscape = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]|\u{1B}\\][^\u{07}]*\u{07}")

/// Removes ANSI escapes and expands tabs so monospace output lines up.
func cleanTerminalText(_ text: String) -> String {
    var out = text
    if out.contains("\u{1B}") {
        out = ansiEscape.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "")
    }
    if out.contains("\t") { out = out.replacingOccurrences(of: "\t", with: "    ") }
    return out
}

struct ClippedText: Equatable {
    var text: String
    var hiddenLines: Int
    var truncated: Bool
}

/// Cuts `text` to `maxLines` lines of at most `maxLineChars` chars and `maxChars` in total.
func clipText(_ text: String, maxLines: Int, maxLineChars: Int, maxChars: Int) -> ClippedText {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    var out = ""
    var truncated = false
    for (index, line) in lines.enumerated() {
        if index >= maxLines || out.count >= maxChars {
            var clipped = out
            while clipped.hasSuffix("\n") { clipped.removeLast() }
            return ClippedText(text: clipped, hiddenLines: lines.count - index, truncated: true)
        }
        if index > 0 { out += "\n" }
        if line.count > maxLineChars {
            out += line.prefix(maxLineChars) + " …"
            truncated = true
        } else {
            out += line
        }
    }
    return ClippedText(text: out, hiddenLines: 0, truncated: truncated)
}
