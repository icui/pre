import EditorCore
import Foundation
import SwiftUI

/// What each host said about the command-line tools chats start there, kept while Pre runs.
@MainActor
public final class HostToolStore: ObservableObject {
    public static let shared = HostToolStore()

    private struct Key: Hashable {
        let hostID: UUID
        /// A profile can have a PATH of its own.
        let profile: String?
        let name: String

        init(_ hostID: UUID, _ profile: String?, _ name: String) {
            self.hostID = hostID
            self.profile = profile?.isEmpty == false ? profile : nil
            self.name = name
        }
    }

    @Published private var tools: [Key: ResolvedTool] = [:]

    /// True only once the host has said so.
    public func isMissing(_ name: String, on hostID: UUID, profile: String?) -> Bool {
        tools[Key(hostID, profile, name)]?.status == .notFound
    }

    @discardableResult
    public func check(_ names: [String], on hostID: UUID, profile: String?, over connection: HostConnection,
                      rereadingShell: Bool = false) async throws -> HostToolReport {
        let report = try await connection.tools(names, profile: profile, rereadingShell: rereadingShell)
        for tool in report.tools { tools[Key(hostID, profile, tool.name)] = tool }
        return report
    }
}

/// A command-line tool with its version and path, in Settings › Environment and Settings › Hosts.
public struct ToolRow: View {
    let tool: ResolvedTool
    /// Why Pre can't do without the tool, said when it's missing.
    let need: String?

    public init(tool: ResolvedTool, need: String? = nil) {
        self.tool = tool
        self.need = need
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            statusIcon
                .frame(width: 16)
                .accessibilityHidden(true)

            Text(tool.name)
                .font(.system(.body, design: .monospaced).weight(.medium))
                .frame(width: 64, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(primaryText)
                    .foregroundStyle(tool.isAvailable ? .primary : .secondary)
                    .popupSafeTextSelection()
                if let path = tool.executablePath {
                    Text(path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.paneSecondary)
                        .popupSafeTextSelection()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(tool.name): \(accessibilitySummary)")
        .accessibilityIdentifier("PreToolRow_\(tool.name)")
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch tool.status {
        case .found:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .versionUnavailable:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .notFound where need != nil:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .notFound:
            Image(systemName: "minus.circle")
                .foregroundStyle(.paneSecondary)
        }
    }

    private var primaryText: String {
        switch tool.status {
        case .found(_, let version):
            return version
        case .versionUnavailable(_, let detail):
            return detail
        case .notFound:
            return need.map { "Not found. \($0)" } ?? "Not found"
        }
    }

    private var accessibilitySummary: String {
        switch tool.status {
        case .found(let path, let version):
            return "\(version) at \(path)"
        case .versionUnavailable(let path, let detail):
            return "\(detail) at \(path)"
        case .notFound:
            return need.map { "Not found. \($0)" } ?? "Not found"
        }
    }
}
