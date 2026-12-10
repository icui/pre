import AppKit

/// Rich text for other apps: links, bold, italic, code and lists, without Pre's colors or the
/// system fonts other apps can't name.
enum RichTextCopy {
    static func rtf(_ text: NSAttributedString) -> Data? {
        let portable = portable(text)
        return portable.rtf(from: NSRange(location: 0, length: portable.length), documentAttributes: [:])
    }

    private static func portable(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: result.length)
        for key in [NSAttributedString.Key.foregroundColor, .backgroundColor, .underlineColor, .strikethroughColor] {
            result.removeAttribute(key, range: all)
        }
        result.enumerateAttributes(in: all) { attributes, range, _ in
            if let font = attributes[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                let mono = traits.contains(.monoSpace) || font.isFixedPitch
                var mask: NSFontTraitMask = []
                if traits.contains(.bold) { mask.insert(.boldFontMask) }
                if traits.contains(.italic) { mask.insert(.italicFontMask) }
                if let font = NSFontManager.shared.font(withFamily: mono ? "Menlo" : "Helvetica", traits: mask,
                                                        weight: 5, size: font.pointSize) {
                    result.addAttribute(.font, value: font, range: range)
                }
            }
            if let link = attributes[.link] {
                let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
                // File links only mean something inside Pre.
                if !["http", "https", "mailto"].contains(url?.scheme?.lowercased() ?? "") {
                    result.removeAttribute(.link, range: range)
                }
            }
        }
        return result
    }

    // MARK: - SwiftUI text

    @MainActor private static var countBeforeCopy: Int?

    /// SwiftUI's selectable text (Markdown preview, tables, code) copies rich text in the pane's
    /// colors, white in Dark Mode, with nothing to override. Rewrites it once its Copy has run.
    @MainActor static func install() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.willSendActionNotification, object: nil, queue: nil) { note in
            let isCopy = (note.userInfo?["MenuItem"] as? NSMenuItem)?.action == #selector(NSText.copy(_:))
            MainActor.assumeIsolated {
                countBeforeCopy = isCopy && !(NSApp.keyWindow?.firstResponder is NSTextView) ? NSPasteboard.general.changeCount : nil
            }
        }
        center.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                let pasteboard = NSPasteboard.general
                defer { countBeforeCopy = nil }
                guard let countBeforeCopy, pasteboard.changeCount != countBeforeCopy,
                      let data = pasteboard.data(forType: .rtf), let string = pasteboard.string(forType: .string),
                      let text = NSAttributedString(rtf: data, documentAttributes: nil), let rtf = rtf(text) else { return }
                pasteboard.clearContents()
                pasteboard.setData(rtf, forType: .rtf)
                pasteboard.setString(string, forType: .string)
            }
        }
    }
}
