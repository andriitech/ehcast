import Foundation

/// Shell code as a reader must see it before trusting it: nothing hidden, padded away or reordered.
struct CommandExcerpt: Equatable, Sendable {
    enum Layout: Sendable {
        /// The code's own lines, for a box that scrolls.
        case lines
        /// One line per command, for a listing where one script must not bury the rest.
        case singleLine
    }

    let text: String
    let isAbridged: Bool

    init(_ code: String, layout: Layout = .lines, limit: Int) {
        self.init(shown: Self.visible(code, layout: layout), limit: limit)
    }

    /// Cut only with a count of what is left, so a cut never reads as the whole command.
    init(shown: String, limit: Int) {
        guard shown.count > limit else {
            text = shown
            isAbridged = false
            return
        }
        let remaining = shown.count - limit
        text = String(localized: "\(String(shown.prefix(limit)))… (\(remaining) more characters)")
        isAbridged = true
    }

    static func visible(_ code: String, layout: Layout) -> String {
        let lines = visibleLines(code)
        switch layout {
        case .singleLine:
            return lines.filter { !$0.isEmpty }.joined(separator: " ⏎ ")
        case .lines:
            var kept: [String] = []
            for line in lines where !(line.isEmpty && (kept.last?.isEmpty ?? true)) {
                kept.append(line)
            }
            if kept.last?.isEmpty == true { kept.removeLast() }
            return kept.joined(separator: "\n")
        }
    }

    private enum Token: Equatable {
        case shown(Unicode.Scalar)
        case space
        case lineBreak
        case named(Unicode.Scalar, count: Int)
    }

    /// Only U+000A ends a line for zsh, so every other break is named rather than drawn.
    private static func visibleLines(_ code: String) -> [String] {
        var lines: [String] = []
        var line = ""
        var pendingSpace = false
        for token in tokens(code) {
            switch token {
            case .lineBreak:
                lines.append(line)
                line = ""
                pendingSpace = false
            case .space:
                pendingSpace = !line.isEmpty
            case .shown(let scalar):
                if pendingSpace { line += " " }
                pendingSpace = false
                line.unicodeScalars.append(scalar)
            case .named(let scalar, let count):
                if pendingSpace { line += " " }
                pendingSpace = false
                line += name(of: scalar, count: count)
            }
        }
        lines.append(line)
        return lines
    }

    private static func tokens(_ code: String) -> [Token] {
        var tokens: [Token] = []
        for character in code {
            let stacked = marks(in: character) > stackedMarkLimit
            for scalar in character.unicodeScalars {
                let token: Token
                if scalar.value == 0x0A {
                    token = .lineBreak
                } else if scalar.value == 0x09 || scalar.value == 0x20 {
                    token = .space
                } else if isHidden(scalar) || (stacked && isMark(scalar)) {
                    token = .named(scalar, count: 1)
                } else {
                    token = .shown(scalar)
                }
                if case .named(let next, _) = token, case .named(let last, let count)? = tokens.last,
                    last == next
                {
                    tokens[tokens.count - 1] = .named(last, count: count + 1)
                } else {
                    tokens.append(token)
                }
            }
        }
        return tokens
    }

    /// Fillers draw blank without being whitespace to the shell, so they can carry a payload.
    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isDefaultIgnorableCodePoint || drawnBlank.contains(scalar.value) { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned,
            .surrogate, .spaceSeparator:
            return true
        default: return false
        }
    }

    /// Braille blank, and U+FFFC, which draws an empty cell without an attachment.
    private static let drawnBlank: Set<UInt32> = [0x2800, 0xFFFC]

    /// A stack of combining marks draws over the lines around it.
    private static let stackedMarkLimit = 4

    private static func marks(in character: Character) -> Int {
        character.unicodeScalars.count(where: isMark)
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        [.nonspacingMark, .enclosingMark].contains(scalar.properties.generalCategory)
    }

    private static func name(of scalar: Unicode.Scalar, count: Int) -> String {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        let code = "U+" + String(repeating: "0", count: max(4 - hex.count, 0)) + hex
        return count > 1 ? "⟨\(code)×\(count)⟩" : "⟨\(code)⟩"
    }
}
