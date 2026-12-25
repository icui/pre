import Foundation

/// How a chat starts Pre's plan tools in propose mode, in each provider's MCP config shape:
/// `pre-mcp` for a chat on this device, `pre-server mcp` for one on a host.
public struct PlanMCPLaunch: Equatable, Sendable {
    /// The MCP server's name in each provider's configuration.
    public static let serverName = "pre"
    /// Every tool it serves, in `tools/list` order.
    public static let toolNames = ["plan_summary", "plan_get_step", "plan_get_current_state", "plan_list", "plan_submit"]

    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]

    /// `pre-mcp`, bound to a local workspace and chat.
    public init(executable: String, workspace: URL, chatID: String, agent: String) {
        self.executable = executable
        arguments = ["--workspace", workspace.path, "--mode", "propose", "--chat", chatID, "--agent", agent]
        environment = [:]
    }

    /// `pre-server mcp` on a host: `session` is the capability the chat's client granted, and the
    /// client answers every call from its own plan. It only works through the owner's private socket.
    public init(server executable: String, session: UUID) {
        self.executable = executable
        arguments = ["mcp"]
        environment = ["PRE_PLAN_SESSION": session.uuidString]
    }

    /// `claude --mcp-config <json>`.
    public var claudeConfigJSON: String {
        var server: [String: Any] = ["type": "stdio", "command": executable, "args": arguments]
        if !environment.isEmpty { server["env"] = environment }
        let object: [String: Any] = ["mcpServers": [Self.serverName: server]]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Claude tool names are `mcp__<server>__<tool>`; allowing the server allows all its tools.
    public static var claudeAllowedTool: String { "mcp__\(serverName)" }

    /// Dotted overrides for Codex `thread/start` / `thread/resume` `config` (the `-c` form).
    public var codexConfig: [String: Any] {
        var config: [String: Any] = ["mcp_servers.\(Self.serverName).command": executable,
                                     "mcp_servers.\(Self.serverName).args": arguments]
        if !environment.isEmpty { config["mcp_servers.\(Self.serverName).env"] = environment }
        return config
    }

    /// One entry of ACP `session/new` / `session/resume` `mcpServers`.
    public var acpServer: [String: Any] {
        ["name": Self.serverName, "command": executable, "args": arguments,
         "env": environment.sorted { $0.key < $1.key }.map { ["name": $0.key, "value": $0.value] }]
    }
}
