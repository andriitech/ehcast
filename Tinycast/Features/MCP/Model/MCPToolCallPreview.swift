import Foundation

/// A call's arguments as the consent dialog shows them: pretty JSON, with every cut said out loud.
struct MCPToolCallPreview: Equatable, Sendable {
    /// Scalars of one escaped string shown before it is cut; a dialog has to stay on screen.
    static let valueLimit = 160
    static let lineLimit = 16
    /// Marks past this many on one base are spelled out, so a stack cannot paint over other lines.
    static let stackedMarkLimit = 3

    /// What the dialog shows, shortened where a value or the whole would not fit.
    let text: String
    /// Every byte the server will receive, for a reader who asks to see all of it.
    let fullText: String
    let isTruncated: Bool

    init(arguments: JSONValue) {
        fullText = Self.render(arguments, indent: "", cap: nil)
        let capped = Self.render(arguments, indent: "", cap: Self.valueLimit)
        let lines = capped.split(separator: "\n", omittingEmptySubsequences: false)
        var shown: [Substring] = []
        var length = 0
        // No more than a page: a dialog taller than the screen would hide lines and its buttons.
        for line in lines {
            length += line.unicodeScalars.count + 1
            guard shown.count < Self.lineLimit, length <= Self.pageLength else { break }
            shown.append(line)
        }
        if shown.count < lines.count {
            text =
                shown.joined(separator: "\n") + "\n"
                + String(localized: "[Shortened. Show the full arguments to see the rest.]")
        } else {
            text = capped
        }
        isTruncated = text != fullText
    }

    /// `fullText` in pieces a dialog can show whole, broken between lines wherever a line fits.
    var pages: [String] { Self.pages(of: fullText, length: Self.pageLength) }

    static let pageLength = 1_200

    /// Counted in scalars, since one grapheme can carry any number of them.
    static func pages(of text: String, length: Int) -> [String] {
        var pages: [String] = []
        var current = String.UnicodeScalarView()
        for line in text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = line
            while true {
                let room = current.isEmpty ? length : length - current.count - 1
                // Counting only as far as the room keeps a huge value from costing a full pass.
                if rest.prefix(room + 1).count <= room {
                    if !current.isEmpty { current.append("\n") }
                    current.append(contentsOf: rest)
                    break
                }
                if !current.isEmpty {
                    pages.append(String(current))
                    current = String.UnicodeScalarView()
                    continue
                }
                pages.append(String(String.UnicodeScalarView(rest.prefix(length))))
                rest = rest.dropFirst(length)
            }
        }
        if !current.isEmpty || pages.isEmpty { pages.append(String(current)) }
        return pages
    }

    private static func render(_ value: JSONValue, indent: String, cap: Int?) -> String {
        let inner = indent + "  "
        switch value {
        case .null: return "null"
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let number): return render(number)
        case .string(let string): return literal(string, cap: cap)
        case .array(let items):
            guard !items.isEmpty else { return "[]" }
            let rows = items.map { inner + render($0, indent: inner, cap: cap) }
            return "[\n" + rows.joined(separator: ",\n") + "\n" + indent + "]"
        case .object(let fields):
            guard !fields.isEmpty else { return "{}" }
            let rows = fields.sorted { $0.key < $1.key }.map { key, field in
                let name = literal(key, cap: cap)
                let body = render(field, indent: inner, cap: cap)
                return "\(inner)\(name): \(body)"
            }
            return "{\n" + rows.joined(separator: ",\n") + "\n" + indent + "}"
        }
    }

    private static func render(_ number: Double) -> String {
        guard number.isFinite, number == number.rounded(), abs(number) < 1e15 else {
            return "\(number)"
        }
        return String(Int64(number))
    }

    private static func literal(_ string: String, cap: Int?) -> String {
        let (body, isCut) = escaped(string, limit: cap)
        guard isCut else { return "\"" + body + "\"" }
        let marker = String(localized: "[Shortened. Full length: \(string.unicodeScalars.count)]")
        return "\"" + body + "…\" " + marker
    }

    /// JSON escaping, plus every invisible character spelled out so nothing can hide in a value.
    private static func escaped(_ string: String, limit: Int?) -> (String, isCut: Bool) {
        var result = ""
        var length = 0
        var marks = 0
        for scalar in string.unicodeScalars {
            let category = scalar.properties.generalCategory
            marks = category == .nonspacingMark || category == .enclosingMark ? marks + 1 : 0
            let piece: String
            switch scalar {
            case "\"": piece = "\\\""
            case "\\": piece = "\\\\"
            case "\n": piece = "\\n"
            case "\r": piece = "\\r"
            case "\t": piece = "\\t"
            default:
                if isInvisible(scalar) || marks > stackedMarkLimit {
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

    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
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
