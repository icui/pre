import Foundation
import Testing
@testable import EditorCore

@Suite("DocumentSearch")
struct DocumentSearchTests {
    @Test("Literal matching with case sensitivity and whole-word boundaries")
    func literalMatchingOptions() throws {
        let text = "foo Foo foobar _foo foo_ (foo)" as NSString

        let insensitive = try DocumentSearch.findMatches(pattern: "foo", in: text)
        #expect(insensitive.wasTruncated == false)
        #expect(insensitive.ranges.count == 6)

        let sensitive = try DocumentSearch.findMatches(
            pattern: "foo",
            in: text,
            options: DocumentSearchOptions(isCaseSensitive: true)
        )
        #expect(sensitive.ranges.count == 5)

        let wholeWord = try DocumentSearch.findMatches(
            pattern: "foo",
            in: text,
            options: DocumentSearchOptions(isCaseSensitive: false, isWholeWord: true)
        )
        // Matches: "foo" (0), "Foo" (4), "(foo)" (26). Excludes "foobar", "_foo", "foo_".
        #expect(wholeWord.ranges == [
            NSRange(location: 0, length: 3),
            NSRange(location: 4, length: 3),
            NSRange(location: 26, length: 3),
        ])
    }

    @Test("Regex matching, invalid regex errors, and truncation limit")
    func regexAndLimits() throws {
        let text = "line 12\nline 345\nline 6" as NSString
        let found = try DocumentSearch.findMatches(
            pattern: #"line (\d+)"#,
            in: text,
            options: DocumentSearchOptions(isRegex: true)
        )
        #expect(found.ranges.count == 3)
        #expect(found.wasTruncated == false)

        let capped = try DocumentSearch.findMatches(
            pattern: #"line (\d+)"#,
            in: text,
            options: DocumentSearchOptions(isRegex: true),
            maxMatches: 2
        )
        #expect(capped.ranges.count == 2)
        #expect(capped.wasTruncated == true)

        #expect(throws: SearchError.self) {
            _ = try DocumentSearch.findMatches(
                pattern: "[unclosed",
                in: text,
                options: DocumentSearchOptions(isRegex: true)
            )
        }
    }

    @Test("Match counting mirrors findMatches with early cap and readable summaries")
    func matchCounting() throws {
        let text = "alpha Alpha alphabet (alpha)" as NSString

        let all = try DocumentSearch.countMatches(pattern: "alpha", in: text)
        #expect(all == DocumentMatchCount(count: 4, wasTruncated: false))
        #expect(all.summary == "4 matches")

        let single = try DocumentSearch.countMatches(
            pattern: "Alpha",
            in: text,
            options: DocumentSearchOptions(isCaseSensitive: true)
        )
        #expect(single == DocumentMatchCount(count: 1, wasTruncated: false))
        #expect(single.summary == "1 match")

        let capped = try DocumentSearch.countMatches(pattern: "alpha", in: text, maxMatches: 2)
        #expect(capped == DocumentMatchCount(count: 2, wasTruncated: true))
        #expect(capped.summary == "2+ matches")

        let cappedOne = try DocumentSearch.countMatches(pattern: "alpha", in: text, maxMatches: 1)
        #expect(cappedOne == DocumentMatchCount(count: 1, wasTruncated: true))
        #expect(cappedOne.summary == "1+ matches")

        let wholeWord = try DocumentSearch.countMatches(
            pattern: "alpha",
            in: text,
            options: DocumentSearchOptions(isWholeWord: true)
        )
        #expect(wholeWord == DocumentMatchCount(count: 3, wasTruncated: false))

        let none = try DocumentSearch.countMatches(pattern: "missing", in: text)
        #expect(none == DocumentMatchCount(count: 0, wasTruncated: false))

        let regex = try DocumentSearch.countMatches(
            pattern: #"alpha\w*"#,
            in: text,
            options: DocumentSearchOptions(isRegex: true),
            maxMatches: 3
        )
        #expect(regex == DocumentMatchCount(count: 3, wasTruncated: true))

        #expect(throws: SearchError.self) {
            _ = try DocumentSearch.countMatches(
                pattern: "[unclosed",
                in: text,
                options: DocumentSearchOptions(isRegex: true)
            )
        }
    }

    @Test("Nearest, next, and previous match navigation with wrap-around")
    func matchNavigation() {
        let matches = [
            NSRange(location: 2, length: 3),
            NSRange(location: 10, length: 3),
            NSRange(location: 20, length: 3),
        ]

        #expect(DocumentSearch.nearestMatchIndex(in: matches, from: 0) == 0)
        #expect(DocumentSearch.nearestMatchIndex(in: matches, from: 2) == 0)
        #expect(DocumentSearch.nearestMatchIndex(in: matches, from: 3) == 1)
        #expect(DocumentSearch.nearestMatchIndex(in: matches, from: 25) == 0)

        // Exact selection steps forward/backward with wrap-around.
        #expect(DocumentSearch.nextMatchIndex(in: matches, currentSelection: matches[0]) == 1)
        #expect(DocumentSearch.nextMatchIndex(in: matches, currentSelection: matches[2]) == 0)
        #expect(DocumentSearch.previousMatchIndex(in: matches, currentSelection: matches[0]) == 2)
        #expect(DocumentSearch.previousMatchIndex(in: matches, currentSelection: matches[2]) == 1)

        // Caret between matches.
        #expect(DocumentSearch.nextMatchIndex(in: matches, currentSelection: NSRange(location: 7, length: 0)) == 1)
        #expect(DocumentSearch.previousMatchIndex(in: matches, currentSelection: NSRange(location: 7, length: 0)) == 0)
        #expect(DocumentSearch.previousMatchIndex(in: matches, currentSelection: NSRange(location: 1, length: 0)) == 2)
    }

    @Test("Replace single match and replace all with regex capture groups")
    func replaceSingleAndAll() throws {
        let source = "prefix alpha_1 middle alpha_2 suffix"
        let ns = source as NSString
        let options = DocumentSearchOptions(isRegex: true)
        let matches = try DocumentSearch.findMatches(pattern: #"alpha_(\d+)"#, in: ns, options: options).ranges
        #expect(matches.count == 2)

        let single = try DocumentSearch.replaceMatch(
            at: 0,
            in: matches,
            text: ns,
            pattern: #"alpha_(\d+)"#,
            replacement: "beta-$1",
            options: options
        )
        #expect(single != nil)
        #expect(single?.applying(to: source) == "prefix beta-1 middle alpha_2 suffix")

        let all = try DocumentSearch.replaceAll(
            in: ns,
            pattern: #"alpha_(\d+)"#,
            replacement: "beta-$1",
            options: options
        )
        #expect(all?.count == 2)
        // Minimal edit range covers only from first match to end of last match.
        #expect(all?.edit.range == NSRange(location: 7, length: 22))
        #expect(all?.edit.applying(to: source) == "prefix beta-1 middle beta-2 suffix")
    }

    @Test("Replace all handles literal growth without looping")
    func replaceAllLiteralGrowth() throws {
        let source = "x a y a z"
        let result = try DocumentSearch.replaceAll(
            in: source as NSString,
            pattern: "a",
            replacement: "aa"
        )
        #expect(result?.count == 2)
        #expect(result?.edit.applying(to: source) == "x aa y aa z")
    }
}
