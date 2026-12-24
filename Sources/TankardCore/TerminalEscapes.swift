/// Terminal colour and cursor codes in text brew passes on. A tap's caveats
/// can carry them (buildkite/buildkite's do), and a text view shows them as
/// "[32m".
public enum TerminalEscapes {
    /// Removes CSI (`ESC [ ... final`) and two-byte `ESC x` sequences.
    public static func strip(_ s: String) -> String {
        var out = ""
        var it = s.unicodeScalars.makeIterator()
        while let c = it.next() {
            guard c == "\u{1B}" else { out.unicodeScalars.append(c); continue }
            guard let next = it.next() else { break }
            if next == "[" {
                // Parameters and intermediates until a final byte 0x40-0x7E.
                while let p = it.next() {
                    if (0x40...0x7E).contains(p.value) { break }
                }
            } else if next == "]" {
                // OSC: until BEL or ESC \.
                while let p = it.next() {
                    if p == "\u{07}" { break }
                    if p == "\u{1B}" { _ = it.next(); break }
                }
            }
        }
        return out
    }
}
