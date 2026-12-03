import Foundation

struct ExtensionDeepLink: Sendable, Equatable {
    enum Route: Sendable, Equatable {
        case command(ExtensionDeepLink)
        case storeInstall(StoreInstall)
    }

    struct StoreInstall: Codable, Sendable, Equatable, Identifiable {
        let handle: String
        let name: String

        var id: String { "\(handle)/\(name)" }
    }

    let ownerOrAuthor: String?
    let extensionName: String
    let commandName: String
    let arguments: [String: String]
    let fallbackText: String?
    let launchType: ExtensionLaunchType
    let launchContext: [String: RenderValue]
    /// As the link spelled it: re-encoding the parsed values would merge contexts that differ.
    var launchContextJSON: String?

    /// `owner/ext` first so a scoped manifest wins over a bare slug collision.
    var extensionCandidates: [String] {
        guard let ownerOrAuthor, !ownerOrAuthor.isEmpty else { return [extensionName] }
        return ["\(ownerOrAuthor)/\(extensionName)", extensionName]
    }

    /// Always asks: a page picked third-party code and its input, maybe to run unseen.
    func consentRequest(commandTitle: String, extensionTitle: String, entryID: String) -> DeepLinkConsentRequest {
        DeepLinkConsentRequest(
            name: commandTitle, extensionName: extensionTitle, parts: consentParts,
            runsInBackground: launchType == .background, key: consentKey(entryID: entryID), asks: true)
    }

    /// Everything the command reads, labelled as the consent question shows it.
    var consentParts: [DeepLinkConsentRequest.Part] {
        var parts: [DeepLinkConsentRequest.Part] = []
        if !arguments.isEmpty, let json = Self.json(arguments) {
            parts.append(.init(label: .arguments, value: json))
        }
        if let fallbackText, !fallbackText.isEmpty { parts.append(.init(label: .text, value: fallbackText)) }
        if let launchContextJSON { parts.append(.init(label: .context, value: launchContextJSON)) }
        return parts
    }

    /// The resolved command with its exact input and launch type, so a grant covers nothing else.
    func consentKey(entryID: String) -> String {
        let values: [(String, String?)] = [
            ("arguments", arguments.isEmpty ? nil : Self.json(arguments)),
            ("context", launchContextJSON), ("fallbackText", fallbackText),
            ("launchType", launchType == .background ? "background" : nil)
        ]
        let items = values.compactMap { name, value in
            value.flatMap(Self.percentEncoded).map { URLQueryItem(name: name, value: $0) }
        }
        return DeepLinkConsentPolicy.key(entryID: entryID, percentEncodedQueryItems: items)
    }

    func matches(manifestName: String) -> Bool {
        let lowered = manifestName.lowercased()
        if extensionCandidates.contains(where: { $0.lowercased() == lowered }) { return true }
        return manifestName.split(separator: "/").last?.lowercased() == extensionName.lowercased()
    }

    /// Every channel answers Raycast's schemes; registering them with macOS is the build's choice.
    static let raycastSchemes: Set<String> = ["raycast", "com.raycast", "raycastinternal"]

    /// `scheme` is the running channel's own, so a fork's or the hardened build's links route too.
    static func claims(_ url: URL, scheme: String) -> Bool {
        guard let linkScheme = url.scheme?.lowercased() else { return false }
        return linkScheme == scheme.lowercased() || raycastSchemes.contains(linkScheme)
    }

    /// Reads back through `route`, owner-scoped names included; `scheme` is the channel's.
    static func url(
        extensionName: String, commandName: String, arguments: [String: String], scheme: String
    ) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "extensions"
        components.path = "/\(extensionName)/\(commandName)"
        if !arguments.isEmpty, let encoded = json(arguments).flatMap(percentEncoded) {
            components.percentEncodedQueryItems = [URLQueryItem(name: "arguments", value: encoded)]
        }
        return components.url
    }

    /// Sorted, so one set of arguments always reads the same.
    private static func json(_ arguments: [String: String]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(arguments)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Encoded strictly, so `parseArguments` reads back exactly what was typed.
    private static func percentEncoded(_ value: String) -> String? {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved)
    }

    static func parse(url: URL, scheme: String) -> ExtensionDeepLink? {
        guard case .command(let link)? = route(url: url, scheme: scheme) else { return nil }
        return link
    }

    /// Host and first path segment unify `raycast://extensions/…` and `com.raycast:/extensions/…`.
    static func route(url: URL, scheme: String) -> Route? {
        guard claims(url, scheme: scheme) else { return nil }
        var segments: [String] = []
        if let host = url.host, !host.isEmpty { segments.append(host) }
        segments += url.pathComponents.filter { $0 != "/" }
        segments = segments.map { $0.removingPercentEncoding ?? $0 }
        guard segments.count >= 3, segments[0].lowercased() == "extensions" else { return nil }
        let body = Array(segments.dropFirst())
        guard body.count >= 2 else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if body.count == 2,
            items.contains(where: { $0.name.lowercased() == "source" && $0.value == "webstore" })
        {
            return .storeInstall(StoreInstall(handle: body[0], name: body[1]))
        }
        let ownerOrAuthor: String?
        let extensionName: String
        let commandName: String
        switch body.count {
        case 2:
            ownerOrAuthor = nil
            extensionName = body[0]
            commandName = body[1]
        case 3:
            ownerOrAuthor = body[0]
            extensionName = body[1]
            commandName = body[2]
        default:
            ownerOrAuthor = body.dropLast(2).joined(separator: "/")
            extensionName = body[body.count - 2]
            commandName = body[body.count - 1]
        }
        guard !extensionName.isEmpty, !commandName.isEmpty else { return nil }
        var arguments: [String: String] = [:]
        var fallbackText: String?
        var launchType = ExtensionLaunchType.userInitiated
        var launchContext: [String: RenderValue] = [:]
        var launchContextJSON: String?
        for item in items {
            switch item.name.lowercased() {
            case "arguments":
                if let raw = item.value { arguments = parseArguments(raw) }
            case "fallbacktext":
                fallbackText = item.value
            case "launchtype", "launch_type":
                launchType = item.value?.lowercased() == "background" ? .background : .userInitiated
            case "context", "launchcontext":
                if let raw = item.value {
                    launchContext = parseContext(raw)
                    launchContextJSON = raw.isEmpty ? nil : raw
                }
            default:
                break
            }
        }
        return .command(
            ExtensionDeepLink(
                ownerOrAuthor: ownerOrAuthor, extensionName: extensionName, commandName: commandName,
                arguments: arguments, fallbackText: fallbackText, launchType: launchType,
                launchContext: launchContext, launchContextJSON: launchContextJSON))
    }

    nonisolated static func parseContext(_ raw: String) -> [String: RenderValue] {
        guard let data = raw.data(using: .utf8),
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [:] }
        return object.mapValues(RenderValue.init(json:))
    }

    /// Raycast sends one URL-encoded JSON object; anything else means no arguments, not a failure.
    nonisolated static func parseArguments(_ raw: String) -> [String: String] {
        guard let data = raw.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data),
            let dict = json as? [String: Any]
        else { return [:] }
        var out: [String: String] = [:]
        for (key, value) in dict {
            if let string = value as? String {
                out[key] = string
            } else if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    out[key] = number.boolValue ? "true" : "false"
                } else {
                    let double = number.doubleValue
                    out[key] =
                        double == double.rounded() && double.magnitude < 1e15
                        ? String(number.int64Value) : String(double)
                }
            } else if value is NSNull {
                out[key] = ""
            }
        }
        return out
    }
}
