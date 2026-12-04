import Foundation
import Observation

/// MCP's action surface: what is running, what the model may call, and who is asked first.
@MainActor
@Observable
final class MCPCoordinator {
    private struct ToolKey: Hashable {
        let server: UUID
        let tool: String
    }

    private let settings: AppSettings
    private let store: MCPSettingsStore
    private let manager: MCPServerManager
    private unowned let core: AppCore
    @ObservationIgnored private let toolGrants: MCPToolGrantStore

    /// Tools each conversation was granted; keyed, since a dialog may outlive a chat switch.
    @ObservationIgnored private var chatGrants: [UUID: Set<ToolKey>] = [:]

    init(
        settings: AppSettings, store: MCPSettingsStore, manager: MCPServerManager, core: AppCore,
        toolGrants: MCPToolGrantStore
    ) {
        self.settings = settings
        self.store = store
        self.manager = manager
        self.core = core
        self.toolGrants = toolGrants
    }

    var isActive: Bool { settings.aiEnabled && settings.mcpEnabled }

    /// Off means off: no connection, no resident process, and nothing offered to a model.
    func applyEnabled() {
        defer { dropWithdrawnServers() }
        guard isActive else {
            core.mcpOAuth.stop()
            manager.stop()
            return
        }
        manager.reconcile(ownServers)
    }

    /// The Codex helper keeps what it was launched with, so a server taken away is taken from it.
    private func dropWithdrawnServers(besides withdrawn: UUID? = nil) {
        let offered = offeredServers.filter { $0.trust != .never && $0.id != withdrawn }
        core.chatGPTSubscription.dropWithdrawnServers(
            keeping: isActive ? Set(offered.map(\.slug)) : [])
    }

    /// Connecting on the way into chat, so the first send does not wait on every handshake.
    func warmUp() {
        guard isActive else { return }
        manager.reconcile(ownServers)
    }

    /// What Ehcast runs itself; Codex and Claude start their own copy of every local server.
    private var ownServers: [MCPServer] {
        MCPApprovalPolicy.runnable(
            store.servers, whileCLIRouteSelected: core.aiChatCoordinator.everyChatRunsItsOwnTools)
    }

    /// A server awaiting approval is neither started here nor handed to a CLI to start.
    private var offeredServers: [MCPServer] { MCPApprovalPolicy.offered(store.servers) }

    var slugs: Set<String> {
        guard isActive else { return [] }
        return Set(offeredServers.map(\.slug))
    }

    /// What a chat's tools menu lists; empty while MCP is off.
    var servers: [MCPServer] {
        guard isActive else { return [] }
        return offeredServers
    }

    func server(slug: String) -> MCPServer? {
        guard isActive else { return nil }
        return offeredServers.first { $0.slug == slug }
    }

    /// What this turn may reach: everything enabled, or one server when `@slug` named it.
    func tools(scopedTo slug: String?) -> [AITool] {
        guard isActive else { return [] }
        let reachable = manager.tools.filter { tool in
            guard slug == nil || tool.serverSlug == slug,
                let server = store.server(id: tool.serverID)
            else { return false }
            return server.trust != .never && !server.isAwaitingApproval
        }
        return MCPToolName.offerable(reachable).map(\.aiTool)
    }

    /// The same list for a CLI route; it starts its own copies, so Ehcast's need not be ready.
    func toolServers(scopedTo slug: String?) async -> [AIToolServer] {
        guard isActive else { return [] }
        let secrets = MCPSecretStore()
        var result: [AIToolServer] = []
        for server in offeredServers
        where server.trust != .never && (slug == nil || server.slug == slug) {
            let stored = secrets.secrets(for: server.id)
            var bearer: String?
            if server.oauth == true { bearer = try? await core.mcpOAuth.lentToken(for: server) }
            guard
                let toolServer = server.toolServer(
                    headerValue: stored.headerValue, environment: stored.environment,
                    bearerToken: bearer)
            else { continue }
            result.append(toolServer)
        }
        return result
    }

    /// Consent for a call a vendor CLI is making, through the same policy and the same dialog.
    func permit(_ call: AIToolServerCall, in chat: UUID) async -> Bool {
        guard isActive, let server = server(slug: call.handle) else { return false }
        // The CLI started its own copy, so a listing is only here when Ehcast runs one too.
        let listed = manager.tools.first { $0.serverID == server.id && $0.name == call.tool }
        let preview = call.arguments.map { MCPToolCallPreview(arguments: $0) }
        return await isPermitted(
            server, tool: call.tool, access: listed?.access ?? .unlisted, arguments: preview,
            in: chat)
    }

    func invoke(_ call: AIToolCall, in chat: UUID) async -> AIToolResult {
        guard let route = MCPToolName.parse(call.name),
            let server = server(slug: route.slug),
            let connection = manager.connection(slug: route.slug)
        else {
            return .failure(call.id, "That tool is no longer connected.")
        }
        let tool: MCPTool
        switch MCPToolName.resolve(call.name, among: connection.tools) {
        case .tool(let resolved): tool = resolved
        case .missing: return .failure(call.id, "That tool is no longer connected.")
        case .ambiguous:
            return .failure(call.id, "That name matches more than one of the server's tools.")
        }
        let arguments = JSONValue(data: Data(call.arguments.utf8)) ?? .object([:])
        guard
            await isPermitted(
                server, tool: tool.name, access: tool.access,
                arguments: MCPToolCallPreview(arguments: arguments), in: chat)
        else {
            return .failure(call.id, "The user declined this tool call.")
        }
        manager.markUsed()
        do {
            let (content, isError) = try await connection.call(tool.name, arguments: arguments)
            return AIToolResult(callID: call.id, content: content, isError: isError)
        } catch {
            return .failure(call.id, error.localizedDescription)
        }
    }

    func signIn(_ server: MCPServer, credentials: MCPOAuth.Credentials) async throws {
        guard isActive else { throw MCPOAuth.Failure.signInRequired }
        try await Self.signIn(server, stored: store.server(id: server.id)) {
            let isSavedEndpoint =
                store.server(id: server.id).map {
                    $0.oauth == true && $0.transport == server.transport
                } ?? false
            if isSavedEndpoint { manager.disconnect(server.id) }
            defer { if isSavedEndpoint { applyEnabled() } }
            let credentials =
                resolvedSecrets(.init(oauth: credentials), for: server).oauth ?? credentials
            try await core.mcpOAuth.signIn(server: server, credentials: credentials)
        }
    }

    /// Discovery and client registration reach the synced URL, so they wait for approval too.
    static func signIn(
        _ server: MCPServer, stored: MCPServer?, contact: () async throws -> Void
    ) async throws {
        guard !server.isAwaitingApproval, stored?.isAwaitingApproval != true else {
            throw ApprovalRequired.beforeSignIn
        }
        try await contact()
    }

    enum ApprovalRequired: LocalizedError {
        case beforeSignIn

        var errorDescription: String? {
            String(localized: "Approve this server before signing in to it.")
        }
    }

    func signOut(_ id: UUID) throws {
        try core.mcpOAuth.signOut(id)
        manager.disconnect(id)
        dropWithdrawnServers(besides: id)
    }

    func status(of id: UUID) -> MCPServerStatus { manager.status(of: id) }

    func save(_ server: MCPServer, secrets: MCPSecretStore.Secrets) throws {
        let keychain = MCPSecretStore()
        let stored = keychain.secrets(for: server.id)
        let resolved = resolvedSecrets(secrets, for: server)
        try keychain.save(resolved, for: server.id)
        if resolved.oauth != stored.oauth { core.mcpOAuth.invalidate(server.id) }
        let previous = store.server(id: server.id)
        // Choosing a trust in Settings is the reader deciding afresh, so earlier tool grants go.
        if previous?.trust != server.trust || previous?.transport != server.transport {
            forgetGrants(for: server.id)
        }
        manager.disconnect(server.id)
        store.save(MCPApprovalPolicy.approved(server))
        applyEnabled()
    }

    /// A synced server brings no credentials, trust or approval: it keeps this Mac's, or waits.
    func applySynced(_ synced: MCPServer) {
        let local = store.server(id: synced.id)
        let twin = local == nil ? store.servers.first(where: { $0.isTwin(of: synced) }) : nil
        if let twin {
            let secrets = MCPSecretStore()
            try? secrets.save(secrets.secrets(for: twin.id), for: synced.id)
        }
        let server = MCPApprovalPolicy.arriving(synced, local: local, twin: twin)
        if local?.transport != synced.transport { forgetGrants(for: server.id) }
        manager.disconnect(server.id)
        store.save(server)
        applyEnabled()
    }

    func remove(_ id: UUID) throws {
        try MCPSecretStore().remove(for: id)
        core.mcpOAuth.invalidate(id)
        forgetGrants(for: id)
        manager.disconnect(id)
        store.remove(id: id)
        applyEnabled()
    }

    func discardUnsaved(_ id: UUID) {
        guard store.server(id: id) == nil else { return }
        core.mcpOAuth.invalidate(id)
        try? MCPSecretStore().remove(for: id)
    }

    func test(_ server: MCPServer, secrets: MCPSecretStore.Secrets) async -> MCPServerStatus {
        await Self.probe(
            server, stored: store.server(id: server.id),
            secrets: { resolvedSecrets(secrets, for: server) }, oauth: core.mcpOAuth)
    }

    /// The stored record decides too, so a draft that dropped the flag cannot run a synced command.
    static func probe(
        _ server: MCPServer, stored: MCPServer?, secrets: () -> MCPSecretStore.Secrets,
        oauth: MCPOAuthManager?
    ) async -> MCPServerStatus {
        guard !server.isAwaitingApproval, stored?.isAwaitingApproval != true else {
            return .failed(String(localized: "Approve this server before testing its connection."))
        }
        let resolved = secrets()
        if server.oauth == true, resolved.oauth?.token == nil { return .signInRequired }
        let connection = MCPServerConnection(server: server, secrets: resolved, oauth: oauth)
        defer { connection.stop() }
        await connection.start()
        return connection.status
    }

    private func resolvedSecrets(
        _ supplied: MCPSecretStore.Secrets, for server: MCPServer
    ) -> MCPSecretStore.Secrets {
        guard let input = supplied.oauth, case .http(let url, _) = server.transport,
            let stored = MCPSecretStore().secrets(for: server.id).oauth,
            stored.clientID == input.clientID, stored.clientSecret == input.clientSecret,
            stored.registration?.resource == (try? MCPOAuth.resource(url))
        else { return supplied }
        var result = supplied
        result.oauth = stored
        return result
    }

    private func isPermitted(
        _ server: MCPServer, tool: String, access: MCPToolAccess, arguments: MCPToolCallPreview?,
        in chat: UUID
    ) async -> Bool {
        let key = ToolKey(server: server.id, tool: tool)
        switch MCPTrustPolicy.decide(
            trust: server.trust, access: access,
            isToolAllowed: toolGrants.isAllowed(tool, on: server),
            isGrantedForChat: chatGrants[chat]?.contains(key) == true)
        {
        case .allow: return true
        case .refuse: return false
        case .ask: break
        }
        let choice = await ask(server, tool: tool, access: access, arguments: arguments)
        // A sync may have changed or withheld the server while the dialog was open.
        guard offeredServers.contains(where: { $0.id == server.id && $0.transport == server.transport })
        else { return false }
        switch choice {
        case .always:
            toolGrants.allow(tool, on: server)
            return true
        case .thisChat:
            chatGrants = Self.granting(key, in: chat, to: chatGrants) { id in
                core.chatHistory.conversation(id: id) != nil || core.aiChats.holder(of: id) != nil
            }
            return true
        case .once:
            return true
        case .refuse:
            return false
        }
    }

    /// Drops the grants of chats since deleted, so deleting one needs no hook here.
    static func granting<Key: Hashable>(
        _ key: Key, in chat: UUID, to grants: [UUID: Set<Key>], chatExists: (UUID) -> Bool
    ) -> [UUID: Set<Key>] {
        var result = grants.filter { $0.key == chat || chatExists($0.key) }
        result[chat, default: []].insert(key)
        return result
    }

    private func forgetGrants(for id: UUID) {
        toolGrants.forget(id)
        chatGrants = chatGrants.mapValues { $0.filter { $0.server != id } }
    }

    /// Escape refuses this one call: a dialog can grant a tool; only Settings withholds a server.
    private func ask(
        _ server: MCPServer, tool: String, access: MCPToolAccess, arguments: MCPToolCallPreview?
    ) async -> MCPTrustChoice {
        var options = MCPTrustPolicy.choices(for: access).map(ConsentOption.choice)
        if arguments?.isTruncated == true { options.insert(.showArguments, at: options.count - 1) }
        // Return refuses a destructive call, so allowing one is always a deliberate pick.
        let defaultIndex =
            access == .destructive
            ? options.count - 1 : options.firstIndex(of: .choice(.thisChat)) ?? 0
        let message = MCPTrustPolicy.consentMessage(tool: tool, access: access, arguments: arguments)
        while true {
            let index = await core.choose(
                title: String(localized: "Let \(MCPVisibleText.title(server.title)) run a tool?"),
                message: message, symbol: "wrench.and.screwdriver",
                options: options.map(\.action), defaultIndex: defaultIndex,
                tone: access == .destructive ? .danger : .neutral)
            guard options.indices.contains(index) else { return .refuse }
            switch options[index] {
            case .choice(let choice): return choice
            case .showArguments:
                if let arguments { await showInFull(arguments, tool: tool) }
            }
        }
    }

    /// Page by page in Ehcast's own dialog, since another app taking focus would dismiss it.
    private func showInFull(_ arguments: MCPToolCallPreview, tool: String) async {
        let pages = arguments.pages
        var page = 0
        while pages.indices.contains(page) {
            var moves: [Int] = []
            var options: [DialogAction] = []
            if page < pages.count - 1 {
                moves.append(1)
                options.append(DialogAction(title: String(localized: "Next Page")))
            }
            if page > 0 {
                moves.append(-1)
                options.append(DialogAction(title: String(localized: "Previous Page")))
            }
            options.append(DialogAction(title: String(localized: "Back"), role: .cancel))
            let index = await core.choose(
                title: String(localized: "Arguments for \u{201C}\(MCPVisibleText.toolName(tool))\u{201D}"),
                message: String(localized: "Page \(page + 1) of \(pages.count)") + "\n\n"
                    + pages[page],
                symbol: "curlybraces", options: options, defaultIndex: 0)
            guard moves.indices.contains(index) else { return }
            page += moves[index]
        }
    }

    private enum ConsentOption: Equatable {
        case choice(MCPTrustChoice)
        case showArguments

        var action: DialogAction {
            switch self {
            case .choice(.always): DialogAction(title: String(localized: "Always Allow This Tool"))
            case .choice(.thisChat): DialogAction(title: String(localized: "Allow This Chat"))
            case .choice(.once): DialogAction(title: String(localized: "Allow Once"))
            case .choice(.refuse):
                DialogAction(title: String(localized: "Don't Allow"), role: .cancel)
            case .showArguments: DialogAction(title: String(localized: "Show Full Arguments"))
            }
        }
    }
}
