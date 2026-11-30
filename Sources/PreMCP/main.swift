import EditorCore
import Foundation

// `pre-mcp`: Pre's stdio MCP server for the project plan. See `PlanMCPServer`.
//   pre-mcp [--workspace <path>] [--mode propose|direct] [--chat <id>] [--agent <name>]

let configuration: PlanMCPServer.Configuration
do {
    configuration = try PlanMCPServer.Configuration(
        arguments: Array(CommandLine.arguments.dropFirst()),
        currentDirectory: URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
    )
} catch {
    FileHandle.standardError.write(Data("pre-mcp: \(error.localizedDescription)\n".utf8))
    exit(64)
}

let server = PlanMCPServer(configuration: configuration)
while let line = readLine(strippingNewline: true) {
    if let reply = server.handle(line: line) {
        FileHandle.standardOutput.write(reply)
    }
}
