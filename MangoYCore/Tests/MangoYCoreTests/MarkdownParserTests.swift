import XCTest
@testable import MangoYCore

/// Markdown 子集的契约（P1 §7.8 第 3 条）。解析器**永不抛错**，认不出就按字面当文本。
final class MarkdownParserTests: XCTestCase {
    private func blocks(_ source: String) -> [MarkdownBlock] {
        MarkdownParser.parse(source)
    }

    private func inline(_ source: String) -> [MarkdownInline] {
        MarkdownParser.parseInline(source)
    }

    func testEmptyAndBlankInputProduceNoBlocks() {
        XCTAssertTrue(blocks("").isEmpty)
        XCTAssertTrue(blocks("\n\n   \n").isEmpty)
    }

    func testHeadingsLevelsOneToSix() {
        XCTAssertEqual(blocks("# 标题"), [.heading(level: 1, inline: [.text("标题")])])
        XCTAssertEqual(blocks("###### 六级"), [.heading(level: 6, inline: [.text("六级")])])
        // 七个 # 不是标题（CommonMark 同样按字面）
        XCTAssertEqual(blocks("####### 七级"), [.paragraph([.text("####### 七级")])])
        // `#` 后没有空格也不是标题
        XCTAssertEqual(blocks("#标签"), [.paragraph([.text("#标签")])])
    }

    func testParagraphKeepsLineBreaksAsSoftBreak() {
        XCTAssertEqual(
            blocks("第一行\n第二行"),
            [.paragraph([.text("第一行"), .softBreak, .text("第二行")])]
        )
    }

    func testUnorderedListWithBulletVariants() {
        let expected: [MarkdownBlock] = [
            .bulletList([
                MarkdownListItem(depth: 0, inline: [.text("甲")]),
                MarkdownListItem(depth: 0, inline: [.text("乙")]),
            ])
        ]
        XCTAssertEqual(blocks("- 甲\n- 乙"), expected)
        XCTAssertEqual(blocks("* 甲\n+ 乙"), expected)
    }

    func testListDepthFromIndentation() {
        let parsed = blocks("- 父\n  - 子\n    - 孙")
        guard case .bulletList(let items) = parsed.first else { return XCTFail("应为列表，实际 \(parsed)") }
        XCTAssertEqual(items.map(\.depth), [0, 1, 2])
    }

    func testTaskListItems() {
        let parsed = blocks("- [ ] 待办\n- [x] 完成")
        guard case .bulletList(let items) = parsed.first else { return XCTFail("应为列表，实际 \(parsed)") }
        XCTAssertEqual(items[0].checked, false)
        XCTAssertEqual(items[0].inline, [.text("待办")])
        XCTAssertEqual(items[1].checked, true)
        XCTAssertEqual(items[1].inline, [.text("完成")])
        XCTAssertNil(blocks("- 普通项").first.flatMap { block -> Bool? in
            if case .bulletList(let items) = block { return items[0].checked }
            return nil
        })
    }

    func testOrderedListKeepsStartNumber() {
        XCTAssertEqual(
            blocks("3. 丙\n4. 丁"),
            [.orderedList(start: 3, items: [
                MarkdownListItem(depth: 0, inline: [.text("丙")]),
                MarkdownListItem(depth: 0, inline: [.text("丁")]),
            ])]
        )
    }

    func testQuoteMergesConsecutiveLines() {
        XCTAssertEqual(
            blocks("> 引用\n> 第二行"),
            [.quote([[.text("引用"), .softBreak, .text("第二行")]])]
        )
    }

    func testFencedCodeBlockKeepsContentVerbatim() {
        XCTAssertEqual(
            blocks("```swift\nlet a = 1\n* 不是列表\n```"),
            [.codeBlock(language: "swift", code: "let a = 1\n* 不是列表")]
        )
        // 没闭合也要吃得下，不能把后面的内容当正文
        XCTAssertEqual(blocks("```\nx"), [.codeBlock(language: "", code: "x")])
    }

    func testRuleAcceptsThreeMarkersWithSpaces() {
        XCTAssertEqual(blocks("---"), [.rule])
        XCTAssertEqual(blocks("- - -"), [.rule])
        XCTAssertEqual(blocks("***"), [.rule])
        XCTAssertEqual(blocks("--"), [.paragraph([.text("--")])])
    }

    func testFormulaBlocks() {
        XCTAssertEqual(blocks("$$E = mc^2$$"), [.formula("E = mc^2")])
        XCTAssertEqual(blocks("$$\n\\int_0^1 x dx\n$$"), [.formula("\\int_0^1 x dx")])
    }

    func testInlineStyles() {
        XCTAssertEqual(inline("**粗**"), [.strong([.text("粗")])])
        XCTAssertEqual(inline("__粗__"), [.strong([.text("粗")])])
        XCTAssertEqual(inline("*斜*"), [.emphasis([.text("斜")])])
        XCTAssertEqual(inline("~~删~~"), [.strikethrough([.text("删")])])
        XCTAssertEqual(inline("`code`"), [.code("code")])
        XCTAssertEqual(inline("$E=mc^2$"), [.formula("E=mc^2")])
    }

    func testInlineLink() {
        XCTAssertEqual(
            inline("[文字](https://example.test/a)"),
            [.link(text: [.text("文字")], url: "https://example.test/a")]
        )
    }

    func testInlineNestingAndMixedText() {
        XCTAssertEqual(
            inline("前 **粗 *斜* 尾** 后"),
            [.text("前 "), .strong([.text("粗 "), .emphasis([.text("斜")]), .text(" 尾")]), .text(" 后")]
        )
    }

    func testUnclosedMarkersStayLiteral() {
        XCTAssertEqual(inline("**没有闭合"), [.text("**没有闭合")])
        XCTAssertEqual(inline("`没有闭合"), [.text("`没有闭合")])
        XCTAssertEqual(inline("$没有闭合"), [.text("$没有闭合")])
        XCTAssertEqual(inline("[文字]没有括号"), [.text("[文字]没有括号")])
    }

    func testEmphasisRequiresNonSpaceInside() {
        // `* 强调 *` 里外侧是空格：按字面，不当斜体（否则列表符号会被误吞）
        XCTAssertEqual(inline("* 强调 *"), [.text("* 强调 *")])
    }

    func testBackslashEscapes() {
        XCTAssertEqual(inline("\\*不是斜体\\*"), [.text("*不是斜体*")])
        XCTAssertEqual(inline("\\`不是代码\\`"), [.text("`不是代码`")])
    }

    func testPlainTextFlatteningForCopyAndSearch() {
        let parsed = blocks("# 标题\n\n- 甲 **粗**\n- [x] 乙\n\n> 引用 `code`")
        let flat = parsed.map(\.plainText).joined(separator: "\n")
        XCTAssertEqual(flat, "标题\n甲 粗\n乙\n引用 code")
    }

    /// 16k 字的块是允许的（§5.3 的上限），解析必须还在毫秒级——用 O(n²) 的扫描会卡住主线程。
    func testLongTextParsesQuickly() {
        let line = "- **要点**：这是一段带 `code` 与 $x^2$ 的说明文字。"
        let source = String(repeating: line + "\n", count: 400)
        XCTAssertGreaterThan(source.count, 8_000)

        let start = Date()
        let parsed = blocks(source)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertLessThan(elapsed, 0.5, "解析 400 行用了 \(elapsed)s")
    }
}
