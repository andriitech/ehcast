import Foundation
import Observation

/// MCP's action surface: what is running, what the model may call, and who is asked first.
@MainActor
@Observable
final class MCPCoordinator {
    private let settings: AppSettings
    private let store: MCPSettingsStore
    private let manager: MCPServerManager
    private unowned let core: AppCore

    /// Servers each conversation was granted; keyed, since a dialog may outlive a chat switch.
    @ObservationIgnored private var chatGrants: [UUID: Set<UUID>] = [:]

    init(
        settings: AppSettings, store: MCPSettingsStore, manager: MCPServerManager, core: AppCore
    ) {
        self.settings = settings
        self.store = store
        self.manager = manager
        self.core = core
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

    /// What Tinycast runs itself; Codex and Claude start their own copy of every local server.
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
        return manager.tools
            .filter { tool in
                guard slug == nil || tool.serverSlug == slug,
                    let server = store.server(id: tool.serverID)
                else { return false }
                return server.trust != .never && !server.isAwaitingApproval
            }
            .map(\.aiTool)
    }

    /// The same list for a CLI route; it starts its own copies, so Tinycast's need not be ready.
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
        return await isPermitted(server, tool: call.tool, in: chat)
    }

    func invoke(_ call: AIToolCall, in chat: UUID) async -> AIToolResult {
        guard let route = MCPToolName.parse(call.name),
            let server = server(slug: route.slug),
            let connection = manager.connection(slug: route.slug)
        else {
            return .failure(call.id, "That tool is no longer connected.")
        }
        guard await isPermitted(server, tool: route.tool, in: chat) else {
            return .failure(call.id, "The user declined this tool call.")
        }
        manager.markUsed()
        do {
            let (content, isError) = try await connection.call(
                route.tool, arguments: JSONValue(data: Data(call.arguments.utf8)) ?? .object([:]))
            return AIToolResult(callID: call.id, content: content, isError: isError)
        } catch {
            return .failure(call.id, error.localizedDescription)
        }
    }

    func signIn(_ server: MCPServer, credentials: MCPOAuth.Credentials) async throws {
        guard isActive else { throw MCPOAuth.Failure.signInRequired }
        let isSavedEndpoint =
            store.server(id: server.id).map {
                $0.oauth == true && $0.transport == server.transport
            } ?? false
        if isSavedEndpoint { manager.disconnect(server.id) }
        defer { if isSavedEndpoint { applyEnabled() } }
        let credentials = resolvedSecrets(.init(oauth: credentials), for: server).oauth ?? credentials
        try await core.mcpOAuth.signIn(server: server, credentials: credentials)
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
        if local?.transport != synced.transport {
            for chat in chatGrants.keys { chatGrants[chat]?.remove(server.id) }
        }
        manager.disconnect(server.id)
        store.save(server)
        applyEnabled()
    }

    func remove(_ id: UUID) throws {
        try MCPSecretStore().remove(for: id)
        core.mcpOAuth.invalidate(id)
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
        let resolved = resolvedSecrets(secrets, for: server)
        if server.oauth == true, resolved.oauth?.token == nil { return .signInRequired }
        let connection = MCPServerConnection(server: server, secrets: resolved, oauth: core.mcpOAuth)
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

    private func isPermitted(_ server: MCPServer, tool: String, in chat: UUID) async -> Bool {
        switch MCPTrustPolicy.decide(
            trust: server.trust, isGrantedForChat: chatGrants[chat]?.contains(server.id) == true)
        {
        case .allow: return true
        case .refuse: return false
        case .ask: break
        }
        let choice = await ask(server, tool: tool)
        // A sync may have changed or withheld the server while the dialog was open.
        guard offeredServers.contains(where: { $0.id == server.id && $0.transport == server.transport })
        else { return false }
        switch choice {
        case .always:
            store.setTrust(.always, for: server.id)
            return true
        case .thisChat:
            chatGrants[chat, default: []].insert(server.id)
            return true
        case .refuse:
            return false
        }
    }

    /// Escape refuses this one call: a dialog can grant a server, only Settings can withhold one.
    private func ask(_ server: MCPServer, tool: String) async -> MCPTrustChoice {
        let choices: [MCPTrustChoice] = [.always, .thisChat, .refuse]
        let index = await core.choose(
            title: String(localized: "Let \(server.title) run its tools?"),
            message: String(
                localized: """
                    The model wants to call \u{201C}\(tool)\u{201D}. Tinycast did not write this \
                    server and cannot vouch for what it does.
                    """),
            symbol: "wrench.and.screwdriver",
            options: [
                DialogAction(title: String(localized: "Always Allow")),
                DialogAction(title: String(localized: "Allow This Chat")),
                DialogAction(title: String(localized: "Don't Allow"), role: .cancel)
            ],
            defaultIndex: 1)
        return choices.indices.contains(index) ? choices[index] : .refuse
    }
}
