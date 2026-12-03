import Foundation

/// The tools the reader always allowed, per server; never synced and never in a backup.
@MainActor
final class MCPToolGrantStore {
    /// A grant holds only while the server runs what it ran when the reader gave it.
    private struct Grant: Codable, Equatable {
        var transport: MCPTransportKind
        var tools: Set<String>
    }

    private let fileURL: URL
    private var grants: [String: Grant]

    init(fileURL: URL = AppPaths.applicationSupport().appending(path: "mcp-tool-grants.json")) {
        self.fileURL = fileURL
        grants =
            (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([String: Grant].self, from: $0) } ?? [:]
    }

    func isAllowed(_ tool: String, on server: MCPServer) -> Bool {
        guard let grant = grants[server.id.uuidString], grant.transport == server.transport
        else { return false }
        return grant.tools.contains(tool)
    }

    func allow(_ tool: String, on server: MCPServer) {
        let key = server.id.uuidString
        var grant = grants[key].flatMap { $0.transport == server.transport ? $0 : nil }
            ?? Grant(transport: server.transport, tools: [])
        grant.tools.insert(tool)
        grants[key] = grant
        persist()
    }

    func forget(_ id: UUID) {
        guard grants.removeValue(forKey: id.uuidString) != nil else { return }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(grants) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
