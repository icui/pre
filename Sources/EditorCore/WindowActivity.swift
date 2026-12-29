import Foundation

/// A chat or task the title bar's Live Activity lists while it runs, waits for the person or is ready to review.
public struct WindowActivityItem: Identifiable, Sendable {
    public enum Kind: Sendable { case needsYou, runningChat, runningTask, background, review }

    public let id: SmartEntry.ID
    public let kind: Kind
    public let title: String
    public let subtitle: String
    public let entry: SmartEntry

    /// What needs the person first, then what runs, works in the background and is ready to review.
    /// `backgroundTasks` counts a chat's work that outlasts its reply.
    public static func items(chats: [ChatSession], runningTasks: [TaskRun],
                             backgroundTasks: (ChatSession) -> Int = { _ in 0 }) -> [WindowActivityItem] {
        var needsYou: [WindowActivityItem] = []
        var running: [WindowActivityItem] = []
        var background: [WindowActivityItem] = []
        var review: [WindowActivityItem] = []

        for chat in chats where !chat.isFinished {
            func item(_ kind: Kind, _ subtitle: String) -> WindowActivityItem {
                WindowActivityItem(id: chat.id, kind: kind, title: chat.title, subtitle: subtitle, entry: chat.entry)
            }
            let provider = chat.provider.shortName
            switch chat.run.badge {
            case .needsYou: needsYou.append(item(.needsYou, "Needs you · \(provider)"))
            case .running: running.append(item(.runningChat, "Running · \(provider)"))
            case .review: review.append(item(.review, "Ready for review · \(provider)"))
            case .failed, .idle, .done:
                let count = backgroundTasks(chat)
                if chat.isRunning {
                    running.append(item(.runningChat, "Running · \(provider)"))
                } else if count > 0 {
                    background.append(item(.background, count == 1 ? "1 background task" : "\(count) background tasks"))
                }
            }
        }
        running += runningTasks.map {
            WindowActivityItem(id: $0.id, kind: .runningTask, title: $0.task.label, subtitle: "Running task", entry: $0.entry)
        }
        return needsYou + running + background + review
    }
}
