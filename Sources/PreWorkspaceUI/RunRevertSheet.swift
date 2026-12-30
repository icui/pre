import EditorCore
import SwiftUI

/// Files about to be reverted from a run's review card, planned against the folder now.
public struct RunRevertRequest: Identifiable {
    public let id = UUID()
    public let plans: [RunRevertPlan]
    public let changes: [RunFileChange]

    public init(plans: [RunRevertPlan], changes: [RunFileChange]) {
        self.plans = plans
        self.changes = changes
    }
}

/// Confirms a revert: what happens to each file, a choice for each overlap with edits made
/// after the run, and what reverting doesn't undo (step 20c).
public struct RunRevertSheet: View {
    let request: RunRevertRequest
    /// The host whose files are reverted, or nil for the files here.
    let hostName: String?
    let apply: ([String: [MergeSide]]) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = Choices()

    public init(request: RunRevertRequest, hostName: String? = nil, apply: @escaping ([String: [MergeSide]]) -> Void) {
        self.request = request
        self.hostName = hostName
        self.apply = apply
    }

    private final class Choices: ObservableObject {
        @Published var sides: [String: [MergeSide]] = [:]
    }

    private var choices: [String: [MergeSide]] {
        get { model.sides }
        nonmutating set { model.sides = newValue }
    }

    private var plans: [RunRevertPlan] { request.plans }
    private var actionable: [RunRevertPlan] {
        // Disabled while the current choices change nothing (Keep Yours on every overlap).
        plans.filter { $0.status == .alreadyReverted || $0.action(choosing: choices[$0.path] ?? []) != nil }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text((plans.count == 1 ? "Revert \(plans[0].path)" : "Revert \(plans.count) Files") + (hostName.map { " on \($0)?" } ?? "?"))
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(plans, id: \.path) { plan in
                        fileSection(plan)
                    }
                }
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            if let hostName {
                Text("Only the files on \(hostName) change. Changes you already brought to this device stay here.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("""
                Revert restores file contents only, byte for byte as they were before the run. It doesn’t undo \
                commands the agent ran, commits, installed packages, or changes outside the main folder, in .git, \
                .pre or ignored files. Binary files and files over 1 MB can’t be reverted. A recreated file gets \
                default permissions.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Revert") {
                    apply(choices)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(actionable.isEmpty)
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 620)
        #endif
    }

    @ViewBuilder
    private func fileSection(_ plan: RunRevertPlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol(plan.status))
                    .foregroundStyle(plan.status == .overlaps ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                Text(plan.path).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            }
            Text(description(plan))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(plan.conflicts.indices, id: \.self) { index in
                overlap(plan, index)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func overlap(_ plan: RunRevertPlan, _ index: Int) -> some View {
        let conflict = plan.conflicts[index]
        let binding = Binding<MergeSide>(
            get: { (choices[plan.path] ?? []).indices.contains(index) ? choices[plan.path]![index] : .mine },
            set: { side in
                var sides = choices[plan.path] ?? Array(repeating: .mine, count: plan.conflicts.count)
                sides[index] = side
                choices[plan.path] = sides
            })
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Overlap at line \(conflict.mineLine)").font(.caption.weight(.semibold))
                Spacer()
                Picker("Overlap at line \(conflict.mineLine) in \(plan.path)", selection: binding) {
                    Text(hostName == nil ? "Keep Yours" : "Keep Current").tag(MergeSide.mine)
                    Text("Use Before Run").tag(MergeSide.theirs)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            version(hostName.map { "Now on \($0)" } ?? "Yours now", conflict.mineText, highlighted: binding.wrappedValue == .mine)
            version("Agent’s version", conflict.baseText, highlighted: false)
            version("Before the run", conflict.theirsText, highlighted: binding.wrappedValue == .theirs)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }

    private func version(_ title: String, _ text: String, highlighted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(highlighted ? .primary : .secondary)
            ScrollView(.horizontal) {
                Text(text.isEmpty ? "(no lines)" : String(text.hasSuffix("\n") ? text.dropLast() : text[...]))
                    .font(.callout.monospaced())
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(RoundedRectangle(cornerRadius: 4)
                .strokeBorder(highlighted ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: highlighted ? 2 : 1))
        }
    }

    private func symbol(_ status: RunRevertPlan.Status) -> String {
        switch status {
        case .clean, .merged: "arrow.uturn.backward"
        case .overlaps: "exclamationmark.triangle"
        case .alreadyReverted: "checkmark"
        case .unavailable: "nosign"
        }
    }

    private func description(_ plan: RunRevertPlan) -> String {
        let kind = request.changes.first { $0.path == plan.path }?.kind
        switch plan.status {
        case .clean:
            return switch kind {
            case .created: "Removes the file the run created."
            case .deleted: "Recreates the file the run deleted."
            default: "Restores the version from before the run."
            }
        case .merged:
            return hostName != nil ? "It was edited after the run. Those edits are kept and only the run’s changes are undone."
                : "You edited it after the run. Your edits are kept and only the run’s changes are undone."
        case .overlaps:
            return hostName != nil ? "Lines the run changed were edited again. Choose what to keep for each overlap; other later edits are kept."
                : "You edited lines the run changed. Choose what to keep for each overlap; your other edits are kept."
        case .alreadyReverted:
            return "Already matches the version from before the run."
        case let .unavailable(reason):
            return "Can’t revert: " + reason
        }
    }
}
