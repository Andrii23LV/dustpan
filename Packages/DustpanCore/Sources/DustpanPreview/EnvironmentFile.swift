import Foundation

enum EnvironmentFile {
    private enum End {
        case closed, open
        /// Programs read such a value in different ways.
        case unclear
    }

    /// The names of the variables. A part of a value must never look like a name,
    /// so reading stops where it is not clear how a value ends.
    static func names(in text: String) -> [String] {
        var names: [String] = []
        // Swift counts "\r\n" as one character that is not equal to "\n".
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        while let line = lines.popFirst() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let match = line.wholeMatch(of: /(?:export\s+)?([A-Za-z_][A-Za-z0-9_.\-]*)\s*=\s*(.*)/) else { break }
            var value = match.2
            // "QWxhZGRpbg==" and "c2VjcmV0dmFsdWU=" are the end of a value from the line above.
            if value.hasPrefix("=") || value.isEmpty && match.1.contains(where: \.isLowercase) { break }
            names.append(String(match.1))
            if let quote = value.first, "\"'`".contains(quote) {
                value = value.dropFirst()
                var end = end(of: value, quote)
                while end == .open, let next = lines.popFirst() { end = Self.end(of: next, quote) }
                guard end == .closed else { break }
            } else {
                // $'…', $(…), <<END and a quote in the middle may go on in the next lines.
                let plain = value.prefix(upTo: value.firstRange(of: /\s#/)?.lowerBound ?? value.endIndex)
                if plain.contains(where: "\"'`".contains) || plain.contains("$(") || plain.contains("<<") { break }
                while value.hasSuffix("\\"), let next = lines.popFirst() { value = next }
            }
        }
        return names
    }

    private static func end(of value: Substring, _ quote: Character) -> End {
        var isEscaped = false
        for index in value.indices {
            if value[index] == quote {
                if isEscaped, quote != "\"" { return .unclear }
                if !isEscaped {
                    let rest = value[value.index(after: index)...].trimmingCharacters(in: .whitespaces)
                    return rest.isEmpty || rest.hasPrefix("#") ? .closed : .unclear
                }
            }
            isEscaped = value[index] == "\\" && !isEscaped
        }
        return .open
    }
}
