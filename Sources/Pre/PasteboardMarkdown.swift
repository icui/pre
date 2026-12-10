import AppKit
import EditorCore

/// Reads formatted text on a pasteboard (HTML from browsers and web apps, RTF from Pages,
/// TextEdit or Notes) as Markdown, through `ClipboardMarkdown`.
enum PasteboardMarkdown {
    /// Markdown for the pasteboard's formatted text, or `nil` when its plain text should be pasted.
    static func markdown(from pasteboard: NSPasteboard) -> String? {
        // Copied links often come with an HTML version too; a lone address pastes as it is.
        if let string = pasteboard.string(forType: .string), ClipboardMarkdown.isBareURL(string) { return nil }
        if let html = pasteboard.string(forType: .html) {
            return ClipboardMarkdown.markdown(fromHTML: html)
        }
        let text: NSAttributedString? = if let rtf = pasteboard.data(forType: .rtf) {
            NSAttributedString(rtf: rtf, documentAttributes: nil)
        } else if let rtfd = pasteboard.data(forType: NSPasteboard.PasteboardType("com.apple.flat-rtfd")) {
            NSAttributedString(rtfd: rtfd, documentAttributes: nil)
        } else {
            nil
        }
        guard let text else { return nil }
        return ClipboardMarkdown.markdown(fromParagraphs: paragraphs(in: text))
    }

    private static func paragraphs(in text: NSAttributedString) -> [ClipboardMarkdown.Paragraph] {
        let string = text.string as NSString
        var result: [ClipboardMarkdown.Paragraph] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
            var range = range
            var depth = 0
            var ordered = false
            if range.length > 0, let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
               let list = style.textLists.last {
                depth = style.textLists.count
                ordered = list.isOrdered
                // Rich text keeps the list marker in the text ("\t•\t"); Markdown writes its own.
                let marker = (string.substring(with: range) as NSString)
                    .range(of: "^\t?[^\t]{0,12}\t", options: .regularExpression)
                if marker.location == 0 {
                    range = NSRange(location: range.location + marker.length, length: range.length - marker.length)
                }
            }
            var runs: [ClipboardMarkdown.Run] = []
            text.enumerateAttributes(in: range) { attributes, runRange, _ in
                let font = attributes[.font] as? NSFont
                let traits = font?.fontDescriptor.symbolicTraits ?? []
                let link: String? = switch attributes[.link] {
                case let url as URL: url.absoluteString
                case let string as String: string
                default: nil
                }
                let piece = string.substring(with: runRange).replacingOccurrences(of: "\u{FFFC}", with: "")
                runs.append(.init(piece, bold: traits.contains(.bold), italic: traits.contains(.italic),
                                  monospaced: traits.contains(.monoSpace) || font?.isFixedPitch == true, link: link))
            }
            result.append(.init(runs: runs, listDepth: depth, ordered: ordered))
        }
        return result
    }
}
