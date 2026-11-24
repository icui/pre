import Foundation

/// Matching options shared by in-page Find & Replace.
public struct DocumentSearchOptions: Equatable, Hashable, Sendable {
    public var isCaseSensitive: Bool
    public var isWholeWord: Bool
    public var isRegex: Bool

    public init(isCaseSensitive: Bool = false, isWholeWord: Bool = false, isRegex: Bool = false) {
        self.isCaseSensitive = isCaseSensitive
        self.isWholeWord = isWholeWord
        self.isRegex = isRegex
    }
}

/// Summary of how many matches a pattern has in a single document.
public struct DocumentMatchCount: Equatable, Hashable, Sendable {
    public let count: Int
    public let wasTruncated: Bool

    public init(count: Int, wasTruncated: Bool = false) {
        self.count = count
        self.wasTruncated = wasTruncated
    }

    public var summary: String {
        let suffix = wasTruncated ? "+" : ""
        let word = count == 1 && !wasTruncated ? "match" : "matches"
        return "\(count)\(suffix) \(word)"
    }
}

/// Pure in-document Find & Replace engine (UTF-16 `NSRange` coordinates matching `NSTextStorage`).
public enum DocumentSearch {
    public static let defaultMaxMatches = 50_000

    /// Counts non-empty matches of `pattern` in `text` without allocating match ranges.
    /// Stops early once `maxMatches` is exceeded so live typing stays responsive on large files.
    public static func countMatches(
        pattern: String,
        in text: NSString,
        options: DocumentSearchOptions = DocumentSearchOptions(),
        maxMatches: Int = defaultMaxMatches
    ) throws -> DocumentMatchCount {
        guard !pattern.isEmpty, text.length > 0 else { return DocumentMatchCount(count: 0) }
        let limit = max(1, maxMatches)
        let fullRange = NSRange(location: 0, length: text.length)

        if options.isRegex {
            let regex = try compileRegex(pattern: pattern, options: options)
            var count = 0
            var wasTruncated = false
            regex.enumerateMatches(in: text as String, options: [], range: fullRange) { result, _, stop in
                guard let result, result.range.length > 0 else { return }
                if count >= limit {
                    wasTruncated = true
                    stop.pointee = true
                    return
                }
                count += 1
            }
            return DocumentMatchCount(count: count, wasTruncated: wasTruncated)
        }

        let compareOptions: NSString.CompareOptions = options.isCaseSensitive ? [] : [.caseInsensitive]
        var count = 0
        var wasTruncated = false
        var cursor = 0
        let length = text.length

        while cursor < length {
            let searchRange = NSRange(location: cursor, length: length - cursor)
            let found = text.range(of: pattern, options: compareOptions, range: searchRange)
            guard found.location != NSNotFound, found.length > 0 else { break }
            if !options.isWholeWord || satisfiesWholeWord(text: text, match: found) {
                if count >= limit {
                    wasTruncated = true
                    break
                }
                count += 1
            }
            cursor = max(cursor + 1, NSMaxRange(found))
        }
        return DocumentMatchCount(count: count, wasTruncated: wasTruncated)
    }

    /// Finds all non-empty UTF-16 ranges matching `pattern` in `text`, sorted ascending by location.
    public static func findMatches(
        pattern: String,
        in text: NSString,
        options: DocumentSearchOptions = DocumentSearchOptions(),
        maxMatches: Int = defaultMaxMatches
    ) throws -> (ranges: [NSRange], wasTruncated: Bool) {
        guard !pattern.isEmpty, text.length > 0 else { return ([], false) }
        let limit = max(1, maxMatches)
        let fullRange = NSRange(location: 0, length: text.length)

        if options.isRegex {
            let regex = try compileRegex(pattern: pattern, options: options)
            var ranges: [NSRange] = []
            var wasTruncated = false
            regex.enumerateMatches(in: text as String, options: [], range: fullRange) { result, _, stop in
                guard let result, result.range.length > 0 else { return }
                if ranges.count >= limit {
                    wasTruncated = true
                    stop.pointee = true
                    return
                }
                ranges.append(result.range)
            }
            return (ranges, wasTruncated)
        }

        let compareOptions: NSString.CompareOptions = options.isCaseSensitive ? [] : [.caseInsensitive]
        var ranges: [NSRange] = []
        var wasTruncated = false
        var cursor = 0
        let length = text.length

        while cursor < length {
            let searchRange = NSRange(location: cursor, length: length - cursor)
            let found = text.range(of: pattern, options: compareOptions, range: searchRange)
            guard found.location != NSNotFound, found.length > 0 else { break }
            if !options.isWholeWord || satisfiesWholeWord(text: text, match: found) {
                if ranges.count >= limit {
                    wasTruncated = true
                    break
                }
                ranges.append(found)
            }
            cursor = max(cursor + 1, NSMaxRange(found))
        }
        return (ranges, wasTruncated)
    }

    /// Index of the match at or immediately after `anchor`, wrapping to `0` if none follow.
    /// Used during incremental typing so the selection stays anchored to the starting caret.
    public static func nearestMatchIndex(in matches: [NSRange], from anchor: Int) -> Int? {
        guard !matches.isEmpty else { return nil }
        // Binary search for the first match with `range.location >= anchor`.
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].location < anchor {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low < matches.count ? low : 0
    }

    /// Index of the next match after `currentSelection`, wrapping around to `0`.
    public static func nextMatchIndex(in matches: [NSRange], currentSelection: NSRange) -> Int? {
        guard !matches.isEmpty else { return nil }
        if let exact = exactMatchIndex(in: matches, selection: currentSelection) {
            return (exact + 1) % matches.count
        }
        let targetOffset = currentSelection.length > 0 ? NSMaxRange(currentSelection) : currentSelection.location
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].location < targetOffset {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low < matches.count ? low : 0
    }

    /// Index of the previous match before `currentSelection`, wrapping around to the last match.
    public static func previousMatchIndex(in matches: [NSRange], currentSelection: NSRange) -> Int? {
        guard !matches.isEmpty else { return nil }
        if let exact = exactMatchIndex(in: matches, selection: currentSelection) {
            return (exact - 1 + matches.count) % matches.count
        }
        let targetOffset = currentSelection.location
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].location < targetOffset {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low > 0 ? low - 1 : matches.count - 1
    }

    /// Binary-searches `matches` (sorted by location) for a range equal to `selection`.
    public static func exactMatchIndex(in matches: [NSRange], selection: NSRange) -> Int? {
        guard selection.length > 0, !matches.isEmpty else { return nil }
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].location < selection.location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low < matches.count && matches[low] == selection {
            return low
        }
        return nil
    }

    /// Computes a single atomic `TextEdit` replacing `matches[index]` (expanding regex backreferences when `isRegex`).
    public static func replaceMatch(
        at index: Int,
        in matches: [NSRange],
        text: NSString,
        pattern: String,
        replacement: String,
        options: DocumentSearchOptions = DocumentSearchOptions()
    ) throws -> TextEdit? {
        guard matches.indices.contains(index), !pattern.isEmpty else { return nil }
        let target = matches[index]
        guard target.location >= 0, NSMaxRange(target) <= text.length else { return nil }

        let expanded: String
        if options.isRegex {
            let regex = try compileRegex(pattern: pattern, options: options)
            if let result = regex.firstMatch(in: text as String, options: [], range: target), result.range == target {
                expanded = regex.replacementString(for: result, in: text as String, offset: 0, template: replacement)
            } else {
                expanded = replacement
            }
        } else {
            expanded = replacement
        }

        let newSelection = NSRange(location: target.location, length: (expanded as NSString).length)
        return TextEdit(range: target, replacement: expanded, selection: newSelection)
    }

    /// Computes one minimal atomic `TextEdit` replacing every match of `pattern` in `text`.
    /// Covers only `firstMatch.location ..< lastMatch.maxRange` so large files stay fast and undo stays compact.
    public static func replaceAll(
        in text: NSString,
        pattern: String,
        replacement: String,
        options: DocumentSearchOptions = DocumentSearchOptions()
    ) throws -> (edit: TextEdit, count: Int)? {
        guard !pattern.isEmpty, text.length > 0 else { return nil }

        if options.isRegex {
            let regex = try compileRegex(pattern: pattern, options: options)
            let fullRange = NSRange(location: 0, length: text.length)
            let results = regex.matches(in: text as String, options: [], range: fullRange)
                .filter { $0.range.length > 0 }
            guard let first = results.first, let last = results.last else { return nil }

            let span = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
            let output = NSMutableString()
            let string = text as String
            var cursor = span.location
            for result in results {
                let r = result.range
                if r.location > cursor {
                    output.append(text.substring(with: NSRange(location: cursor, length: r.location - cursor)))
                }
                output.append(regex.replacementString(for: result, in: string, offset: 0, template: replacement))
                cursor = NSMaxRange(r)
            }
            let replaced = output as String
            let edit = TextEdit(
                range: span,
                replacement: replaced,
                selection: NSRange(location: span.location + (replaced as NSString).length, length: 0)
            )
            return (edit, results.count)
        }

        let (matches, _) = try findMatches(pattern: pattern, in: text, options: options, maxMatches: Int.max)
        guard let first = matches.first, let last = matches.last else { return nil }

        let span = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let output = NSMutableString()
        var cursor = span.location
        for r in matches {
            if r.location > cursor {
                output.append(text.substring(with: NSRange(location: cursor, length: r.location - cursor)))
            }
            output.append(replacement)
            cursor = NSMaxRange(r)
        }
        let replaced = output as String
        let edit = TextEdit(
            range: span,
            replacement: replaced,
            selection: NSRange(location: span.location + (replaced as NSString).length, length: 0)
        )
        return (edit, matches.count)
    }

    // MARK: - Internals

    private static func compileRegex(pattern: String, options: DocumentSearchOptions) throws -> NSRegularExpression {
        let effective = options.isWholeWord ? "(?:\\b(?:\(pattern))\\b)" : pattern
        var regexOptions: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.isCaseSensitive { regexOptions.insert(.caseInsensitive) }
        do {
            return try NSRegularExpression(pattern: effective, options: regexOptions)
        } catch {
            throw SearchError.invalidRegex(error.localizedDescription)
        }
    }

    private static func satisfiesWholeWord(text: NSString, match: NSRange) -> Bool {
        let firstIsWord = isWordUnit(text.character(at: match.location))
        let lastIsWord = isWordUnit(text.character(at: NSMaxRange(match) - 1))

        let beforeIsWord = match.location > 0 && isWordUnit(text.character(at: match.location - 1))
        let afterIsWord = NSMaxRange(match) < text.length && isWordUnit(text.character(at: NSMaxRange(match)))

        return (beforeIsWord != firstIsWord) && (afterIsWord != lastIsWord)
    }

    private static func isWordUnit(_ unit: unichar) -> Bool {
        if unit == 0x5F { return true } // '_'
        if (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) {
            return true
        }
        guard let scalar = UnicodeScalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }
}
