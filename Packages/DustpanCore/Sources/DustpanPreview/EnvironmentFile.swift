import Foundation

enum EnvironmentFile {
    /// The names of the variables. A part of a value must never look like a name,
    /// so reading stops at the first line that is not clear.
    static func names(in text: String) -> [String] {
        var names: [String] = []
        // Swift counts "\r\n" as one character that is not equal to "\n".
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        while let line = lines.popFirst() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let match = line.wholeMatch(of: /(?:export\s+)?([A-Za-z_][A-Za-z0-9_.\-]*)\s*=\s*(.*)/),
                // "QWxhZGRpbg==" is the end of a value.
                !match.2.hasPrefix("=")
            else { break }
            names.append(String(match.1))
            var value = match.2
            if let quote = value.first, "\"'`".contains(quote) {
                value = value.dropFirst()
                while !closes(value, quote) {
                    guard let next = lines.popFirst() else { return names }
                    value = next
                }
            } else {
                while value.hasSuffix("\\"), let next = lines.popFirst() { value = next }
            }
        }
        return names
    }

    private static func closes(_ value: Substring, _ quote: Character) -> Bool {
        var isEscaped = false
        for character in value {
            if character == quote, !isEscaped { return true }
            isEscaped = character == "\\" && !isEscaped
        }
        return false
    }
}
