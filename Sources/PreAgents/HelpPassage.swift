import Foundation

/// A section of the bundled Pre Help passed to a chat when the question is about Pre.
public struct HelpPassage: Codable, Hashable, Sendable {
    /// The topic's file name without extension (`04-terminal-and-tasks`).
    public var topicID: String
    public var topicTitle: String
    public var heading: String
    /// The section's Markdown, bounded.
    public var text: String

    /// Names the passage on the message it was sent with.
    public var label: String { "\(topicTitle) › \(heading)" }

    public init(topicID: String, topicTitle: String, heading: String, text: String) {
        self.topicID = topicID
        self.topicTitle = topicTitle
        self.heading = heading
        self.text = text
    }
}
