import Foundation

/// What a tool says it does, from its MCP annotations: the server's own word, never verified.
enum MCPToolAccess: Equatable, Sendable {
    /// The only kind a server-wide Always Allow covers.
    case readOnly
    /// Unannotated, or a write the server did not mark destructive.
    case writes
    case destructive
    /// No listing to read annotations from, as on a CLI route: it may be destructive.
    case unlisted

    init(annotations: JSONValue?) {
        let hints = annotations?.objectValue ?? [:]
        // A tool claiming both is taken at its more dangerous word.
        if hints["destructiveHint"]?.boolValue == true {
            self = .destructive
        } else if hints["readOnlyHint"]?.boolValue == true {
            self = .readOnly
        } else {
            self = .writes
        }
    }
}

/// Whether one call may run, from the server's standing trust and what the reader granted the tool.
enum MCPTrustPolicy {
    enum Verdict: Equatable, Sendable {
        case allow
        case ask
        case refuse
    }

    /// Every grant names one tool; a server's Always Allow reaches only the tools that read.
    static func decide(
        trust: MCPTrust, access: MCPToolAccess, isToolAllowed: Bool, isGrantedForChat: Bool
    ) -> Verdict {
        if trust == .never { return .refuse }
        if access == .destructive || access == .unlisted { return .ask }
        if isToolAllowed || isGrantedForChat { return .allow }
        return trust == .always && access == .readOnly ? .allow : .ask
    }

    /// The dialog's buttons, refusal last; a tool that may destroy is offered nothing that lasts.
    static func choices(for access: MCPToolAccess) -> [MCPTrustChoice] {
        switch access {
        case .destructive, .unlisted: [.once, .refuse]
        case .readOnly, .writes: [.always, .thisChat, .refuse]
        }
    }

    /// `arguments` is nil where the provider runs the call itself and never shows them to us.
    static func consentMessage(
        tool: String, access: MCPToolAccess, arguments: MCPToolCallPreview?
    ) -> String {
        var paragraphs = [
            String(localized: "The model wants to call \u{201C}\(MCPVisibleText.toolName(tool))\u{201D}."),
            String(localized: "Tinycast did not write this server and cannot vouch for what it does.")
        ]
        if access == .destructive {
            paragraphs.append(
                String(localized: "The server marks this tool destructive, so every call asks first."))
        }
        if let arguments {
            paragraphs.append(String(localized: "It sends these arguments:"))
            paragraphs.append(arguments.text)
        } else {
            paragraphs.append(String(localized: "This provider does not show Tinycast the arguments."))
        }
        return paragraphs.joined(separator: "\n\n")
    }
}

/// What the reader chose in the dialog, for the one tool it named. Only Settings withholds a server.
enum MCPTrustChoice: Equatable, Sendable {
    case always
    case thisChat
    case once
    case refuse
}
