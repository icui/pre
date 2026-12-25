import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

struct ChatMathTests {
    private func text(_ blocks: [ChatMarkdownBlock]) -> [String] {
        blocks.compactMap { if case let .paragraph(text, _) = $0 { String(text.characters) } else { nil } }
    }

    @Test func convertsSymbolsScriptsAndFractions() {
        #expect(ChatMath.plainText(#"\alpha \le \beta"#) == "α ≤ β")
        #expect(ChatMath.plainText(#"\frac{a+b}{2}"#) == "(a + b)/2")
        #expect(ChatMath.plainText(#"\frac{\sqrt{\pi}}{2n}"#) == "√π/2n")
        #expect(ChatMath.plainText(#"\frac{1}{(a)+(b)}"#) == "1/((a) + (b))")
        #expect(ChatMath.plainText(#"\frac{(a+b)}{2}"#) == "(a + b)/2")
        #expect(ChatMath.plainText(#"\sqrt{x+1} \ne -1"#) == "√(x + 1) ≠ −1")
        #expect(ChatMath.plainText(#"\mathbb{R}^n \to \mathbb{R}"#) == "ℝn → ℝ")
        #expect(ChatMath.plainText(#"O(n \log n)"#) == "O(n log n)")

        let runs = ChatMath.runs("x^{2} + y_i")
        #expect(runs.first == MathRun("x", MathStyle(italic: true)))
        #expect(runs.contains(MathRun("2", MathStyle(scripts: [.superscript]))))
        #expect(runs.last == MathRun("i", MathStyle(italic: true, scripts: [.subscript])))
    }

    @Test func leavesUnsupportedLatexRaw() {
        #expect(ChatMath.runs(#"\begin{pmatrix}1\end{pmatrix}"#) == [MathRun(#"\begin{pmatrix}1\end{pmatrix}"#, MathStyle(raw: true))])
        #expect(ChatMath.runs(#"\frac{a"#).first?.style.raw == true)
        #expect(ChatMath.runs(#"\weird x"#).first == MathRun(#"\weird"#, MathStyle(raw: true)))
    }

    @Test func findsInlineMathButNotPricesCodeOrEscapes() {
        #expect(text(ChatMarkdownBlock.parse("Use $x_i$ and \\(y_j\\) here")) == ["Use xi and yj here"])
        #expect(text(ChatMarkdownBlock.parse("It costs $5 and $10.")) == ["It costs $5 and $10."])
        #expect(text(ChatMarkdownBlock.parse("At $5 per item, the total is $5n$.")) == ["At $5 per item, the total is 5n."])
        #expect(text(ChatMarkdownBlock.parse("Run `echo $HOME $x$` now")) == ["Run echo $HOME $x$ now"])
        #expect(text(ChatMarkdownBlock.parse(#"Pay \$5, not $ x$"#)) == ["Pay $5, not $ x$"])
    }

    @Test func mathInsideBoldKeepsBoldAndMarksMath() throws {
        guard case let .paragraph(text, _) = try #require(ChatMarkdownBlock.parse("**Cost $n^2$**").first) else {
            Issue.record("expected a paragraph")
            return
        }
        let squared = try #require(text.runs.first { $0[MathStyleAttribute.self]?.scripts == [.superscript] })
        #expect(squared.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
    }

    @Test func splitsDisplayEquations() {
        #expect(ChatSegment.parse("Before\n$$\nE = mc^2\n$$\nAfter")
            == [.prose("Before"), .math("E = mc^2"), .prose("After")])
        #expect(ChatSegment.parse(#"\[a+b\]"#) == [.math("a+b")])
        #expect(ChatSegment.parse("$$\nunclosed") == [.prose("$$\nunclosed")])
        #expect(ChatSegment.parse("$$x$$.\nMore text\n$$y$$")
            == [.math("x"), .prose(".\nMore text"), .math("y")])
        #expect(ChatSegment.parse("$$\na + b\n$$, where a > 0") == [.math("a + b"), .prose(", where a > 0")])
    }
}
