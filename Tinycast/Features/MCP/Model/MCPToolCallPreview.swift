import Foundation

/// A call's arguments as the consent dialog shows them: pretty JSON, with every cut said out loud.
struct MCPToolCallPreview: Equatable, Sendable {
    /// Characters of one string shown before it is cut; a dialog has to stay on screen.
    static let valueLimit = 160
    static let lineLimit = 16

    /// What the dialog shows, shortened where a value or the whole would not fit.
    let text: String
    /// Every byte the server will receive, for a reader who asks to see all of it.
    let fullText: String
    let isTruncated: Bool

    init(arguments: JSONValue) {
        fullText = Self.render(arguments, indent: "", cap: nil)
        let capped = Self.render(arguments, indent: "", cap: Self.valueLimit)
        let lines = capped.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > Self.lineLimit {
            text =
                lines.prefix(Self.lineLimit).joined(separator: "\n") + "\n"
                + String(localized: "[Shortened. Show the full arguments to see the rest.]")
        } else {
            text = capped
        }
        isTruncated = text != fullText
    }

    /// `fullText` in pieces a dialog can show whole, broken between lines wherever a line fits.
    var pages: [String] { Self.pages(of: fullText, length: Self.pageLength) }

    static let pageLength = 1_200

    static func pages(of text: String, length: Int) -> [String] {
        var pages: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = Substring(line)
            while true {
                let room = current.isEmpty ? length : length - current.count - 1
                // Counting only as far as the room keeps a huge value from costing a full pass.
                if rest.prefix(room + 1).count <= room {
                    current = current.isEmpty ? String(rest) : current + "\n" + rest
                    break
                }
                if !current.isEmpty {
                    pages.append(current)
                    current = ""
                    continue
                }
                pages.append(String(rest.prefix(length)))
                rest = rest.dropFirst(length)
            }
        }
        if !current.isEmpty || pages.isEmpty { pages.append(current) }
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
        guard let cap, string.count > cap else { return "\"" + escaped(string) + "\"" }
        let marker = String(localized: "[Shortened. Full length: \(string.count)]")
        return "\"" + escaped(String(string.prefix(cap))) + "…\" " + marker
    }

    /// JSON escaping, plus every invisible character spelled out so nothing can hide in a value.
    private static func escaped(_ string: String) -> String {
        var result = ""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if isInvisible(scalar) {
                    for unit in String(scalar).utf16 {
                        let hex = String(unit, radix: 16, uppercase: true)
                        result += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                    }
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }

    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned,
            .surrogate:
            true
        case .spaceSeparator: scalar != " "
        default: false
        }
    }
}
