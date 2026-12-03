import SwiftUI

struct MCPSettingsSection: View {
    @Environment(MainAppLink.self) private var mainApp
    @Environment(AppSettings.self) private var appSettings
    @Environment(MCPSettingsStore.self) private var store
    @State private var editor: MCPServerEditorTarget?
    @State private var pendingRemoval: MCPServer?
    @State private var removing: MCPServer?
    @State private var approving: MCPServer?
    @State private var revoking: MCPToolGrantTarget?
    @State private var rowError: String?

    var body: some View {
        @Bindable var appSettings = appSettings
        Section {
            Toggle(isOn: $appSettings.mcpEnabled) {
                SettingsRowTitle(.aiMCPServers, "Enable MCP servers")
            }
            Group {
                if store.servers.isEmpty {
                    Text("No MCP servers yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.servers) { server in
                        MCPServerRow(
                            server: server, status: mainApp.status.mcpStatuses[server.id] ?? .stopped,
                            onApprove: { approving = server },
                            onEdit: { editor = MCPServerEditorTarget(server: server, isNew: false) },
                            onRemove: { pendingRemoval = server })
                        ForEach(mainApp.status.mcpToolGrants[server.id] ?? [], id: \.self) { tool in
                            MCPToolGrantRow(tool: tool, server: server) {
                                revoking = MCPToolGrantTarget(server: server.id, tool: tool)
                            }
                        }
                    }
                }
                Button {
                    editor = MCPServerEditorTarget(server: MCPServer(), isNew: true)
                } label: {
                    Label {
                        SettingsRowTitle(.aiMCPServers, "Add MCP Server")
                    } icon: {
                        Image(systemName: "plus")
                            .foregroundStyle(.primary)
                    }
                }
            }
            .settingsEnabled(appSettings.mcpEnabled)
            if let rowError {
                Label(rowError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        } header: {
            SettingsSectionHeader(.aiMCPServers)
        } footer: {
            Text("Type @slug to address one server. A chat asks before its first tool call.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .settingsEditorPanel(item: $editor) { target in
            MCPServerEditor(target: target, onSave: save, onCancel: { editor = nil })
        }
        .confirmationDialog(
            pendingRemoval.map { String(localized: "Remove \($0.title)?") }
                ?? String(localized: "Remove this server?"),
            isPresented: removalBinding, presenting: pendingRemoval
        ) { server in
            Button("Remove", role: .destructive) {
                pendingRemoval = nil
                removing = server
            }
        } message: { _ in
            Text("Its tools stop being offered, and its stored credentials are deleted.")
        }
        .task(id: removing?.id) {
            guard let server = removing else { return }
            await remove(server)
            if removing?.id == server.id { removing = nil }
        }
        .task(id: revoking) {
            guard let target = revoking else { return }
            await revoke(target)
            if revoking == target { revoking = nil }
        }
        .task(id: approving?.id) {
            guard let server = approving else { return }
            await approve(server)
            if approving?.id == server.id { approving = nil }
        }
    }

    private var removalBinding: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    /// A returned message is shown in the panel; nil closes it.
    private func save(_ server: MCPServer, _ secrets: MCPSecretStore.Secrets) async -> String? {
        do {
            try await mainApp.callMCP(.save(server, secrets))
            editor = nil
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return String(localized: "The credentials could not be saved to your login Keychain.")
        }
    }

    /// Saving from this Mac is the approval, so the row approves exactly what it shows.
    private func approve(_ server: MCPServer) async {
        do {
            try await mainApp.callMCP(.save(server, MCPSecretStore().secrets(for: server.id)))
            rowError = nil
        } catch is CancellationError {
            return
        } catch {
            rowError = String(localized: "The credentials could not be saved to your login Keychain.")
        }
    }

    private func revoke(_ target: MCPToolGrantTarget) async {
        do {
            try await mainApp.callMCP(.revokeToolGrant(target.server, tool: target.tool))
            rowError = nil
        } catch is CancellationError {
            return
        } catch {
            rowError = error.localizedDescription
        }
    }

    private func remove(_ server: MCPServer) async {
        do {
            try await mainApp.callMCP(.remove(server.id))
            rowError = nil
        } catch is CancellationError {
            return
        } catch {
            rowError = String(
                localized: """
                    \(server.title) was kept: its credentials could not be removed from your login \
                    Keychain.
                    """)
        }
    }
}

private struct MCPToolGrantTarget: Hashable {
    let server: UUID
    let tool: String
}

/// One tool the reader chose Always Allow This Tool for; revoking makes its next call ask again.
struct MCPToolGrantRow: View {
    let tool: String
    let server: MCPServer
    let onRevoke: () -> Void

    var shownTool: String { MCPVisibleText.toolName(tool) }

    var body: some View {
        SettingsRow(
            title: shownTool,
            subtitle: "@\(server.slug) · \(String(localized: "Always Allowed"))"
        ) {
            Image(systemName: "checkmark.shield")
                .foregroundStyle(.secondary)
        } trailing: {
            Button("Revoke", action: onRevoke)
                .help("Revoke \(shownTool)")
                .accessibilityLabel("Revoke \(shownTool)")
        }
        .padding(.leading, Theme.Spacing.xl)
    }
}

private struct MCPServerRow: View {
    let server: MCPServer
    let status: MCPServerStatus
    let onApprove: () -> Void
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        SettingsRow(
            title: server.title, subtitle: subtitle,
            // Truncation, middle-first, could hide the very argument being approved.
            subtitleLineLimit: server.isAwaitingApproval ? .max : 1
        ) {
            Image(systemName: "wrench.and.screwdriver")
                .foregroundStyle(.primary)
        } trailing: {
            if server.isAwaitingApproval {
                Button("Approve", action: onApprove)
                    .help("Approve \(server.title)")
                    .accessibilityLabel("Approve \(server.title)")
            }
            Button(action: onEdit) { Image(systemName: "pencil") }
                .buttonStyle(.plain)
                .help("Edit \(server.title)")
                .accessibilityLabel("Edit \(server.title)")
            Button(action: onRemove) {
                Image(systemName: "trash").foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("Remove \(server.title)")
            .accessibilityLabel("Remove \(server.title)")
        }
    }

    /// The slug leads, because it is the half a reader has to type into the composer.
    private var subtitle: String {
        guard !server.isAwaitingApproval else {
            let state = String(localized: "Needs Approval")
            return "@\(server.slug) · \(state) · \(server.transport.commandLine)"
        }
        let state = server.isEnabled ? status.label : String(localized: "Disabled")
        return "@\(server.slug) · \(state) · \(server.transport.summary)"
    }
}
