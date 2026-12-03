import Foundation

/// How Tinycast reaches a server. Secrets are never here — only the names that address them.
enum MCPTransportKind: Codable, Equatable, Hashable, Sendable {
    case http(url: String, headerName: String)
    case stdio(command: String, arguments: [String], environmentKeys: [String])

    static let defaultHeaderName = "Authorization"

    var summary: String {
        switch self {
        case .http(let url, _): return url
        case .stdio(let command, let arguments, _):
            return ([command] + arguments).joined(separator: " ")
        }
    }

    /// What runs, each argument's bounds shown, with the names of the variables it is handed.
    var commandLine: String {
        switch self {
        case .http(let url, _): return url
        case .stdio(let command, let arguments, let environmentKeys):
            let variables = environmentKeys.map { "\(Self.quoted($0))=…" }
            return (variables + ([command] + arguments).map(Self.quoted)).joined(separator: " ")
        }
    }

    private static let bareScalars = CharacterSet.alphanumerics.union(
        CharacterSet(charactersIn: "-_./=:@%+,~"))

    /// Shell-style quoting; an invisible character is spelled out so no argument can hide in one.
    private static func quoted(_ word: String) -> String {
        if !word.isEmpty, word.unicodeScalars.allSatisfy({ $0.isASCII && bareScalars.contains($0) }) {
            return word
        }
        var visible = ""
        for scalar in word.unicodeScalars {
            if isInvisible(scalar) {
                visible += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            } else {
                visible += scalar == "'" ? #"'\''"# : String(scalar)
            }
        }
        return "'\(visible)'"
    }

    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        case .spaceSeparator: scalar != " "
        default: false
        }
    }
}

/// Whether a server's tools may run: `.ask` puts the first call of a chat through a dialog.
enum MCPTrust: String, CaseIterable, Codable, Identifiable, Sendable {
    case ask
    case always
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return String(localized: "Ask Each Chat")
        case .always: return String(localized: "Always Allow Read-Only Tools")
        case .never: return String(localized: "Never Allow")
        }
    }
}

struct MCPServer: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var slug: String
    var transport: MCPTransportKind
    var isEnabled: Bool
    var trust: MCPTrust
    var oauth: Bool?
    /// This Mac's own, never synced: absent is approved, the shape every server had before sync.
    var awaitsApproval: Bool?

    init(
        id: UUID = UUID(), name: String = "", slug: String = "",
        transport: MCPTransportKind = .http(
            url: "", headerName: MCPTransportKind.defaultHeaderName),
        isEnabled: Bool = true, trust: MCPTrust = .ask
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.transport = transport
        self.isEnabled = isEnabled
        self.trust = trust
    }

    var isAwaitingApproval: Bool { awaitsApproval == true }

    var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? slug : trimmed
    }

    /// The same server set up separately, as on two Macs before they sync.
    func isTwin(of other: MCPServer) -> Bool {
        name == other.name && transport == other.transport
    }

    /// The shape a CLI runs itself; `bearerToken` is the OAuth session's, lent for the turn.
    func toolServer(
        headerValue: String, environment: [String: String], bearerToken: String?
    ) -> AIToolServer? {
        switch transport {
        case .http(let url, let headerName):
            guard !url.isEmpty else { return nil }
            if let bearerToken {
                return AIToolServer(
                    handle: slug, title: title,
                    transport: .url(
                        url, headerName: MCPTransportKind.defaultHeaderName,
                        headerValue: "Bearer \(bearerToken)"))
            }
            // Signed out, an OAuth server could only earn a 401 the CLI cannot explain.
            guard oauth != true else { return nil }
            let name = headerName.trimmingCharacters(in: .whitespaces)
            let value = name.isEmpty ? "" : headerValue
            return AIToolServer(
                handle: slug, title: title,
                transport: .url(url, headerName: name, headerValue: value))
        case .stdio(let command, let arguments, let environmentKeys):
            guard !command.isEmpty else { return nil }
            let values = environment.filter { environmentKeys.contains($0.key) }
            return AIToolServer(
                handle: slug, title: title,
                transport: .command(path: command, arguments: arguments, environment: values))
        }
    }

    /// A CLI route starts its own copy of a local server, so one here would only run it twice.
    func runsInTinycast(whileCLIRouteSelected cliRoute: Bool) -> Bool {
        guard cliRoute, case .stdio = transport else { return true }
        return false
    }
}

/// The handle `@slug` addresses, derived from the name so nobody has to invent a second one.
enum MCPSlug {
    static let maxLength = 24

    static func make(from name: String, existing: Set<String>) -> String {
        let base = normalize(name)
        guard existing.contains(base) else { return base }
        // A suffix rather than a refusal: two servers may honestly want the same name.
        for suffix in 2...99 {
            let candidate = "\(base.prefix(maxLength - 3))-\(suffix)"
            if !existing.contains(candidate) { return candidate }
        }
        return UUID().uuidString.prefix(8).lowercased()
    }

    static func normalize(_ name: String) -> String {
        var slug = ""
        var pendingSeparator = false
        for character in name.lowercased() {
            if character.isLetter || character.isNumber {
                if pendingSeparator, !slug.isEmpty { slug.append("-") }
                pendingSeparator = false
                slug.append(character)
            } else {
                pendingSeparator = true
            }
            if slug.count >= maxLength { break }
        }
        return slug.isEmpty ? "server" : slug
    }
}
