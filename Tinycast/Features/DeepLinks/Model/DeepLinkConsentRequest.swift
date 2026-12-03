import Foundation

/// The question a link from outside asks before it runs, for a built-in and an extension alike.
struct DeepLinkConsentRequest: Equatable, Sendable {
    /// One labelled piece of input, so a long piece can never push another out of sight.
    struct Part: Equatable, Sendable {
        enum Label: Sendable {
            case arguments, text, context
        }

        let label: Label
        let value: String

        /// Cut only with a count of what is left, and with line breaks and direction marks shown.
        var excerptLine: String { line(showing: DeepLinkConsentRequest.excerpt(value)) }

        var fullLine: String { line(showing: value) }

        var isAbridged: Bool { DeepLinkConsentRequest.visible(value).count > excerptLength }

        private func line(showing shown: String) -> String {
            switch label {
            case .arguments: String(localized: "Arguments: \(shown)")
            case .text: String(localized: "Text: \(shown)")
            case .context: String(localized: "Context: \(shown)")
            }
        }
    }

    static let excerptLength = 280

    let name: String
    /// Set for an extension command, whose name alone doesn't say whose code runs.
    var extensionName: String?
    var parts: [Part] = []
    var runsInBackground = false
    /// What Always Allow stores: the target and its exact input.
    let key: String
    let asks: Bool

    var title: String { String(localized: "Run “\(Self.visible(name))” from a link?") }

    func message(from source: DeepLinkSource) -> String {
        var lines = [opening(from: source)]
        lines += parts.map(\.excerptLine)
        if let extensionName = extensionName.map(Self.visible) {
            lines.append(String(localized: "Provided by the “\(extensionName)” extension."))
        }
        if runsInBackground {
            lines.append(String(localized: "It runs in the background, so you won’t see it run."))
        }
        lines.append(String(localized: "Allow only links you trust."))
        return lines.joined(separator: "\n")
    }

    var isAbridged: Bool { parts.contains(where: \.isAbridged) }

    private func opening(from source: DeepLinkSource) -> String {
        switch (source, parts.isEmpty) {
        case (.outside, true): String(localized: "An app or web page asked Tinycast to run this.")
        case (.outside, false): String(localized: "An app or web page asked Tinycast to run this with:")
        case (.quicklink, true): String(localized: "A quicklink asked Tinycast to run this.")
        case (.quicklink, false): String(localized: "A quicklink asked Tinycast to run this with:")
        }
    }

    /// Every part whole, as the target reads it, for the reader to check before allowing it.
    var fullInput: String { parts.map(\.fullLine).joined(separator: "\n") }

    static func excerpt(_ value: String) -> String {
        let shown = visible(value)
        guard shown.count > excerptLength else { return shown }
        let remaining = shown.count - excerptLength
        return String(localized: "\(String(shown.prefix(excerptLength)))… (\(remaining) more characters)")
    }

    /// A line break would fake a line of the question, and a direction mark reorders what it shows.
    static func visible(_ value: String) -> String {
        var shown = String.UnicodeScalarView()
        for scalar in value.unicodeScalars { shown.append(visible(scalar)) }
        return String(String(shown).map { isLegible($0) ? $0 : "\u{FFFD}" })
    }

    /// An invisible scalar, such as a tag character, carries text a target reads and nobody sees.
    private static func visible(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        switch scalar.value {
        case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: "⏎"
        case 0x09: " "
        case 0x00...0x1F, 0x7F...0x9F: "\u{FFFD}"
        case 0x200C, 0x200D, 0xFE0E, 0xFE0F: scalar
        default: scalar.properties.isDefaultIgnorableCodePoint ? "\u{FFFD}" : scalar
        }
    }

    /// The longest emoji sequence is 10 scalars; a stack of marks draws over the lines around it.
    private static func isLegible(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        let marks = scalars.count {
            [.nonspacingMark, .enclosingMark].contains($0.properties.generalCategory)
        }
        return scalars.count <= 10 && marks <= 4
    }
}
