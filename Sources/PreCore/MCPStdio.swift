import Foundation

/// The tools one stdio MCP server offers. Local `pre-mcp` and remote `pre-server mcp` share
/// `MCPStdio` and differ only in the provider.
public protocol MCPToolProvider {
    var instructions: String { get }
    var tools: [[String: Any]] { get }
    /// Run one tool; the text and whether it failed.
    func call(_ name: String, arguments: [String: Any]) -> (String, Bool)
}

/// Newline-delimited JSON-RPC 2.0 for MCP over standard input and output: `initialize`, `ping`,
/// `tools/list` and `tools/call`.
public struct MCPStdio {
    public static let latestProtocolVersion = "2025-06-18"
    public let serverName: String
    public let serverVersion: String

    public init(serverName: String, serverVersion: String) {
        self.serverName = serverName
        self.serverVersion = serverVersion
    }

    /// The reply line for one request line; `nil` for notifications and blank lines.
    public func handle(line: String, provider: MCPToolProvider) -> Data? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let message = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            return Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            return Self.encode(["jsonrpc": "2.0", "id": id, "result": [
                "protocolVersion": requested ?? Self.latestProtocolVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": serverName, "version": serverVersion],
                "instructions": provider.instructions
            ]])
        case "ping":
            return Self.encode(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
        case "tools/list":
            return Self.encode(["jsonrpc": "2.0", "id": id, "result": ["tools": provider.tools]])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let (text, isError) = provider.call(name, arguments: arguments)
            return Self.encode(["jsonrpc": "2.0", "id": id, "result": [
                "content": [["type": "text", "text": text]],
                "isError": isError
            ]])
        default:
            return Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    public static func encode(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        data.append(0x0A)
        return data
    }
}
