import Foundation

/// Whether a server may run on this Mac. Approval is local: what sync brings waits for the reader.
enum MCPApprovalPolicy {
    /// An arriving record keeps this Mac's trust and approval only while it runs the same thing.
    static func arriving(_ synced: MCPServer, local: MCPServer?, twin: MCPServer?) -> MCPServer {
        var server = synced
        if let local {
            let isSameTransport = local.transport == synced.transport
            server.trust = isSameTransport || local.trust == .never ? local.trust : .ask
            server.awaitsApproval = isSameTransport ? local.awaitsApproval : true
        } else if let twin {
            server.trust = twin.trust
            server.awaitsApproval = twin.awaitsApproval
        } else {
            server.trust = .ask
            server.awaitsApproval = true
        }
        if server.awaitsApproval != true { server.awaitsApproval = nil }
        return server
    }

    /// Adding or editing a server on this Mac is the approval.
    static func approved(_ server: MCPServer) -> MCPServer {
        var server = server
        server.awaitsApproval = nil
        return server
    }

    /// What a record carries to another Mac: neither trust nor approval travels.
    static func outgoing(_ server: MCPServer) -> MCPServer {
        var server = server
        server.trust = .ask
        server.awaitsApproval = nil
        return server
    }

    /// What may be offered to a chat or handed to a CLI route, which would start it itself.
    static func offered(_ servers: [MCPServer]) -> [MCPServer] {
        servers.filter { $0.isEnabled && !$0.isAwaitingApproval }
    }

    /// What Tinycast starts itself; a Never Allow server could only sit there unused.
    static func runnable(_ servers: [MCPServer], whileCLIRouteSelected cliRoute: Bool) -> [MCPServer] {
        offered(servers).filter {
            $0.trust != .never && $0.runsInTinycast(whileCLIRouteSelected: cliRoute)
        }
    }
}
