import Foundation

/// Server-chosen text as a dialog shows it: no line break, invisible scalar or stack of marks.
enum MCPVisibleText {
    /// Marks past this many on one base are spelled out, so a stack cannot paint over other lines.
    static let stackedMarkLimit = 3
    /// Scalars of a tool name or server title shown once escaped, so a name cannot fill a dialog.
    static let nameLimit = 80

    /// Every localization quotes a tool name, so no quote mark of its own may close those quotes.
    static func toolName(_ string: String) -> String {
        oneLine(string, spellingQuotes: true)
    }

    /// A title's smart apostrophe is common, and it still cannot add a line, so its quotes stay.
    static func title(_ string: String) -> String {
        oneLine(string, spellingQuotes: false)
    }

    private static func oneLine(_ string: String, spellingQuotes: Bool) -> String {
        let (body, isCut) = escaped(
            string, limit: nameLimit, quotingJSON: false, spellingQuotes: spellingQuotes)
        return isCut ? body + "…" : body
    }

    /// Line breaks and invisible scalars spelled out; `quotingJSON` also escapes `"` and `\`.
    static func escaped(
        _ string: String, limit: Int?, quotingJSON: Bool, spellingQuotes: Bool = false
    ) -> (String, isCut: Bool) {
        var result = ""
        var length = 0
        var marks = 0
        for scalar in string.unicodeScalars {
            let category = scalar.properties.generalCategory
            marks = category == .nonspacingMark || category == .enclosingMark ? marks + 1 : 0
            let piece: String
            switch scalar {
            case "\"" where quotingJSON: piece = "\\\""
            case "\\" where quotingJSON: piece = "\\\\"
            case "\n": piece = "\\n"
            case "\r": piece = "\\r"
            case "\t": piece = "\\t"
            default:
                if isInvisible(scalar) || marks > stackedMarkLimit
                    || spellingQuotes && isTypographicQuote(scalar)
                {
                    piece = String(scalar).utf16.map { unit in
                        let hex = String(unit, radix: 16, uppercase: true)
                        return "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                    }.joined()
                } else {
                    piece = String(scalar)
                }
            }
            let pieceLength = piece.unicodeScalars.count
            if let limit, length + pieceLength > limit { return (result, true) }
            result += piece
            length += pieceLength
        }
        return (result, false)
    }

    /// ASCII quotes stay: no localization quotes a tool name with them.
    private static func isTypographicQuote(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isQuotationMark && scalar != "\"" && scalar != "'"
    }

    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        // Variation selectors and Hangul fillers draw nothing, and can carry a hidden payload.
        if scalar.properties.isDefaultIgnorableCodePoint { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned,
            .surrogate:
            return true
        case .spaceSeparator: return scalar != " "
        default: return false
        }
    }
}
