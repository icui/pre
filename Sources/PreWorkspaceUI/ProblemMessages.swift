import EditorCore
import SwiftUI

extension TaskProblem.Severity {
    public var symbolName: String {
        switch self {
        case .error: "xmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        }
    }

    public var color: Color {
        switch self {
        case .error: .red
        case .warning: .orange
        case .info: .secondary
        }
    }
}

/// The messages of the task problems on one editor line, shown in a popover after jumping from the
/// Problems list or task output, or when choosing a highlighted line number.
public struct ProblemMessages: View {
    public static let width: CGFloat = 420
    private let problems: [TaskProblem]
    private let width: CGFloat

    public init(problems: [TaskProblem], width: CGFloat = Self.width) {
        self.problems = problems
        self.width = width
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(problems) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: problem.severity.symbolName)
                        .foregroundStyle(problem.severity.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.message.isEmpty ? problem.rawLine : problem.message)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(problem.taskLabel) · line \(problem.locationLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
