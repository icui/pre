import Foundation

/// Images pasted into a chat, saved under `.pre/chats/images/` so the attachment keeps only a
/// path: the chat file stays small and the transcript can still show the image after a relaunch.
/// Each provider gets the image natively (Claude: base64 `image` block, Codex: `localImage`,
/// Antigravity: ACP `image` block), read from that file when the turn starts.
public enum ChatImages {
    /// One image as a provider receives it.
    public struct Payload: Equatable, Sendable {
        public let path: String
        public let mediaType: String
        public let data: Data

        public var base64: String { data.base64EncodedString() }
    }

    /// The image attachments' files, in order. A file that's gone is left out.
    public static func payloads(in attachments: [ChatAttachment]) -> [Payload] {
        attachments.compactMap { attachment in
            guard attachment.kind == .image, let path = attachment.path,
                  let data = FileManager.default.contents(atPath: path) else { return nil }
            return Payload(path: path, mediaType: mediaType(forPath: path), data: data)
        }
    }

    static func mediaType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        default: "image/png"
        }
    }
}
