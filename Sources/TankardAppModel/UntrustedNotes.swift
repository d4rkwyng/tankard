import Foundation
import TankardCore

/// A stranger's release notes as a short plain-text list: no HTML, pictures,
/// addresses or hidden characters. Every kind of list GitHub shows is read,
/// and a section with only sentences gives its first one.
enum UntrustedNotes {
    /// Longer notes are cut here.
    static let sizeLimit = 60_000
    static let lineLimit = 2_000

    private enum Block {
        case heading(String)
        case bullet(String, top: Bool)
        case text(String)
    }

    static func summary(_ body: String, limit: Int = 12) -> ReleaseNotesSummary {
        var sections: [(heading: String?, changes: [String], texts: [String])] = [(nil, [], [])]
        for b in blocks(String(body.prefix(sizeLimit))) {
            switch b {
            case .heading(let h):
                sections.append((h, [], []))
            case .bullet(let s, let top):
                if top, !isNoise(s) { sections[sections.count - 1].changes.append(s) }
            case .text(let s):
                if !isNoise(s) { sections[sections.count - 1].texts.append(s) }
            }
        }
        // The lines before the first list or heading say "This release…":
        // shown only when there is nothing else.
        let onlyText = sections.dropFirst().allSatisfy { $0.changes.isEmpty && $0.texts.isEmpty } && sections[0].changes.isEmpty
        var items: [ReleaseNotesSummary.Item] = []
        var shown = 0, total = 0
        for (i, s) in sections.enumerated() {
            let lines = !s.changes.isEmpty ? s.changes : i > 0 ? Array(s.texts.prefix(1)) : onlyText ? s.texts : []
            var heading = s.heading.flatMap { $0.isEmpty ? nil : ReleaseNotesSummary.capped($0) }
            for line in lines.map(ReleaseNotesSummary.lead) where line.contains(where: { $0.isLetter || $0.isNumber }) {
                total += 1
                guard shown < limit else { continue }
                if let h = heading { items.append(.heading(h)); heading = nil }
                items.append(.bullet(line))
                shown += 1
            }
        }
        return ReleaseNotesSummary(items: items, more: total - shown)
    }

    /// GitHub's own additions, not changes.
    private static func isNoise(_ s: String) -> Bool {
        s.contains("made their first contribution") || s.replacingOccurrences(of: "*", with: "").hasPrefix("Full Changelog")
    }

    private static func blocks(_ body: String) -> [Block] {
        var out: [Block] = []
        var fence: String?
        var base = 0            // the current list's indent
        var open = false        // the last block goes on with the next line
        var inList = false
        for raw in withoutComments(visible(body)).split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(raw.prefix(lineLimit)).replacingOccurrences(of: "\t", with: "    ")
            let t = raw.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if t.hasPrefix(f) { fence = nil }
                continue
            }
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence = String(t.prefix(3)); open = false; continue }
            if t.isEmpty { open = false; continue }
            if t.hasPrefix(">") || t.hasPrefix("|") || t.allSatisfy({ "-=*_ ".contains($0) }) { open = false; continue }
            let indent = raw.prefix { $0 == " " }.count
            if t.hasPrefix("#"), let r = t.range(of: "^#{1,6} +", options: .regularExpression) {
                out.append(.heading(plain(String(t[r.upperBound...]))))
                (open, inList) = (false, false)
            } else if let r = t.range(of: #"^([-*+•]|[0-9]{1,3}[.)]) +"#, options: .regularExpression) {
                if !inList || indent < base { base = indent }
                inList = true
                out.append(.bullet(text(String(t[r.upperBound...])), top: indent <= base + 1))
                open = true
            } else if open, let last = out.last {
                switch last {
                case .bullet(let s, let top): out[out.count - 1] = .bullet(joined(s, t), top: top)
                case .text(let s): out[out.count - 1] = .text(joined(s, t))
                case .heading: break
                }
            } else if !(inList && indent > base) {
                inList = false
                // "**Features**" and "Bug fixes:" on a line of their own.
                let bold = t.hasPrefix("**") && t.dropFirst(2).range(of: "**").map { t[$0.upperBound...].allSatisfy { $0 == ":" } } == true
                if bold || (t.hasSuffix(":") && t.count <= 60) {
                    var h = plain(t)
                    while h.hasSuffix(":") { h.removeLast() }
                    out.append(.heading(h))
                } else {
                    out.append(.text(text(t)))
                    open = true
                }
            }
        }
        return out
    }

    private static func joined(_ s: String, _ line: String) -> String {
        s.utf8.count > lineLimit ? s : s + " " + text(line)
    }

    /// One line's words, "**" kept for `lead`.
    private static func text(_ s: String) -> String {
        var t = s
        for (pattern, with) in rules { t = t.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        for (code, c) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: code, with: c)
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func plain(_ s: String) -> String {
        ReleaseNotesSummary.plain(text(s))
    }

    private static let rules: [(String, String)] = [
        (#"^\[[ xX]\] "#, ""),                                            // a check box
        (#"!\[[^\]]*\](\([^)]*\)|\[[^\]]*\])"#, ""),                      // a picture
        (#"\[([^\[\]]*)\]\([^)]*\)"#, "$1"),                              // [words](address)
        (#"\[([^\[\]]+)\]\[[^\]]*\]"#, "$1"),                             // [words][1]
        (#"</?[A-Za-z][^<>]*>"#, ""),                                     // HTML, <https://…>
        (#"https?://github\.com/[\w.-]+/[\w.-]+/(pull|issues)/([0-9]+)[^\s)\],]*"#, "#$2"),
        (#"[A-Za-z][A-Za-z0-9+.-]*://\S*"#, ""),
        (#"(^|\s)(\(\s*\)|\[\s*\])"#, "$1"),                              // what an address left; "name()" stays
        (#",? by @[\w-]+(\[bot\])?((,| and|, and)? @[\w-]+(\[bot\])?)*( in (#[0-9]+))$"#, " ($6)"),  // GitHub's generated lines
        (#" \(?[0-9a-f]{12,40}\)?$"#, ""),                                // a commit
        (#"\s{2,}"#, " "),
    ]

    /// `<!-- … -->`, over any number of lines; an open one hides the rest.
    private static func withoutComments(_ s: String) -> String {
        var out = "", rest = Substring(s)
        while let a = rest.range(of: "<!--") {
            out += rest[..<a.lowerBound]
            guard let b = rest[a.upperBound...].range(of: "-->") else { return out }
            rest = rest[b.upperBound...]
        }
        return out + rest
    }

    /// Without color codes, control characters and the invisible ones that
    /// reorder or hide text (the emoji joiner stays).
    private static func visible(_ s: String) -> String {
        let s = TerminalEscapes.strip(s.replacingOccurrences(of: "\r\n", with: "\n"))
        return String(String.UnicodeScalarView(s.unicodeScalars.filter {
            if $0 == "\n" || $0 == "\t" || $0 == "\u{200D}" { return true }
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return false
            default: return true
            }
        }))
    }
}
