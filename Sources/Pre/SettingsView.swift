import EditorCore
import SwiftUI

/// Native macOS Settings scene (`⌘,`): environment capture, `PATH` override, and resolved CLI versions.
struct SettingsView: View {
    @ObservedObject var store: AppEnvironmentStore

    @ObservedObject private var syntax = SyntaxPreferences.shared

    var body: some View {
        Form {
            Section("Syntax Highlighting") {
                Picker("Theme", selection: $syntax.selection) {
                    Text("Built-in").tag("")
                    ForEach(syntax.choices.keys.sorted(), id: \.self) { Text($0).tag($0) }
                    if !syntax.selection.isEmpty && syntax.choices[syntax.selection] == nil {
                        Text("\(syntax.selection) (unavailable)").tag(syntax.selection)
                    }
                }
                if !syntax.problems.isEmpty {
                    ScrollView { Text(syntax.problems.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 64)
                }
            }
            environmentSection
            toolsSection
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            store.startIfNeeded()
            if store.resolvedTools.isEmpty && !store.isCheckingTools {
                store.refreshTools()
            }
        }
    }

    private var environmentSection: some View {
        Section {
            LabeledContent("Shell Environment") {
                HStack(spacing: 10) {
                    if store.isCapturingShell {
                        ProgressView()
                            .controlSize(.small)
                        Text("Capturing login shell…")
                            .foregroundStyle(.secondary)
                    } else {
                        sourceLabel
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Button("Reload") {
                        store.reloadShellEnvironment()
                    }
                    .controlSize(.small)
                    .disabled(store.isCapturingShell)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("PATH Override") {
                    HStack(spacing: 8) {
                        TextField(
                            "PATH Override",
                            text: $store.pathOverride,
                            prompt: Text("/opt/homebrew/bin:~/.local/bin")
                        )
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                        .multilineTextAlignment(.leading)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320)
                        .onSubmit {
                            store.refreshTools()
                        }
                        .accessibilityIdentifier("PrePathOverrideField")

                        if !store.pathOverride.isEmpty {
                            Button("Clear") {
                                store.clearPathOverride()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Text("Colon-separated directories prepended to your login shell’s PATH (~ is expanded; include $PATH to place them elsewhere).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Effective PATH") {
                Text(store.effectivePath.isEmpty ? "—" : store.effectivePath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 360, alignment: .trailing)
                    .accessibilityIdentifier("PreEffectivePathValue")
            }
        } header: {
            Text("Environment")
        }
    }

    private var toolsSection: some View {
        Section {
            if store.resolvedTools.isEmpty && (store.isCapturingShell || store.isCheckingTools) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking installed tools…")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(store.resolvedTools) { tool in
                    ToolRow(tool: tool)
                }
            }
        } header: {
            HStack {
                Text("Command-Line Tools")
                Spacer()
                if store.isCheckingTools {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Check Now") {
                    store.refreshTools()
                }
                .controlSize(.small)
                .disabled(store.isCheckingTools || store.isCapturingShell)
            }
        }
    }

    @ViewBuilder
    private var sourceLabel: some View {
        switch store.shellEnvironment?.source {
        case .loginShell(let shell):
            Label("Captured from \(shell)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
                .symbolRenderingMode(.hierarchical)
                .accessibilityIdentifier("PreShellSourceLabel")
        case .fallback(let shell, let reason):
            VStack(alignment: .trailing, spacing: 2) {
                Label("Fallback (\(shell))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("PreShellSourceLabel")
        case nil:
            Text("Pending")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("PreShellSourceLabel")
        }
    }
}

private struct ToolRow: View {
    let tool: ResolvedTool

    var body: some View {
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
                    .textSelection(.enabled)
                if let path = tool.executablePath {
                    Text(path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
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
        case .notFound:
            Image(systemName: "minus.circle")
                .foregroundStyle(.secondary)
        }
    }

    private var primaryText: String {
        switch tool.status {
        case .found(_, let version):
            return version
        case .versionUnavailable(_, let detail):
            return detail
        case .notFound:
            return "Not found"
        }
    }

    private var accessibilitySummary: String {
        switch tool.status {
        case .found(let path, let version):
            return "\(version) at \(path)"
        case .versionUnavailable(let path, let detail):
            return "\(detail) at \(path)"
        case .notFound:
            return "Not found"
        }
    }
}
