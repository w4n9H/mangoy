import XCTest
@testable import MangoYCore

/// P2a §9 第 1、2 条：三个原话 + 引用抽取边界。**纯函数、不碰真实磁盘**（`fileExists` 注入）。
final class InputParserTests: XCTestCase {

    private func parse(_ raw: String,
                       canvas: UUID? = nil,
                       selectedBlock: UUID? = nil,
                       exists: @escaping (String) -> Bool = { _ in true }) -> ParsedInput {
        InputParser.parse(raw, context: ParseContext(canvas: canvas, selectedBlock: selectedBlock),
                          fileExists: exists)
    }

    // MARK: - 三个原话（§9 第 1 条）

    func testURLSentenceKeepsBothTheURLAndTheInstruction() {
        let out = parse("你分析一下这个网页 http://example.com/doris")
        XCTAssertEqual(out.sources, [.url("http://example.com/doris")])
        XCTAssertEqual(out.instruction, "你分析一下这个网页")
    }

    func testStockSentenceHasNoSourceOnlyInstruction() {
        let raw = "我对小米近期的股价比较有信心，你给我分析一下"
        let out = parse(raw)
        XCTAssertEqual(out.sources, [])
        XCTAssertEqual(out.instruction, raw)
    }

    func testFilePathSentenceIsExtractedEvenWhenFileIsMissing() {
        let out = parse("分析一下 /x/y.md 这个文件", exists: { _ in false })
        XCTAssertEqual(out.sources, [.missingFile("/x/y.md")], "不存在的路径要标出来，不能悄悄变主题")
        XCTAssertEqual(out.instruction, "分析一下 这个文件")
    }

    func testExistingFileIsDocumentSource() {
        let out = parse("分析一下 /x/y.md 这个文件", exists: { $0 == "/x/y.md" })
        XCTAssertEqual(out.sources, [.file(URL(fileURLWithPath: "/x/y.md"))])
        XCTAssertEqual(out.instruction, "分析一下 这个文件")
    }

    // MARK: - 引用抽取边界（§9 第 2 条）

    func testTrailingChinesePunctuationIsNotPartOfURL() {
        let out = parse("看看 https://example.com/a。")
        XCTAssertEqual(out.sources, [.url("https://example.com/a")])
        XCTAssertEqual(out.instruction, "看看")
    }

    func testURLInsideChineseParentheses() {
        let out = parse("（见 https://example.com/a/b）")
        XCTAssertEqual(out.sources, [.url("https://example.com/a/b")])
        XCTAssertFalse(out.instruction.contains("http"), "引用要从指令里挖掉：\(out.instruction)")
    }

    func testURLStopsAtCJKCharacters() {
        let out = parse("看http://example.com/a这个页面")
        XCTAssertEqual(out.sources, [.url("http://example.com/a")], "中文不该被吞进 URL")
        XCTAssertEqual(out.instruction, "看这个页面")
    }

    func testMultipleURLsKeepAppearanceOrder() {
        let out = parse("对比 https://a.example/1 和 https://b.example/2 两页")
        XCTAssertEqual(out.sources, [.url("https://a.example/1"), .url("https://b.example/2")])
        XCTAssertEqual(out.instruction, "对比 和 两页")
    }

    func testTildePathIsExpandedBeforeCheckingExistence() {
        let expanded = ("~/notes/a.md" as NSString).expandingTildeInPath
        let out = parse("读 ~/notes/a.md", exists: { $0 == expanded })
        XCTAssertEqual(out.sources, [.file(URL(fileURLWithPath: expanded))])
    }

    func testOnlySourcesLeavesEmptyInstruction() {
        let out = parse("  https://example.com/a  ")
        XCTAssertEqual(out.sources, [.url("https://example.com/a")])
        XCTAssertEqual(out.instruction, "")
        XCTAssertFalse(out.hasInstruction, "只剩引用时语义是「整理这些来源」")
    }

    // MARK: - 作用域（§2）

    func testScopeComesFromContext() {
        let canvas = UUID()
        let block = UUID()
        XCTAssertEqual(parse("改短").scope, .new)
        XCTAssertEqual(parse("改短", canvas: canvas).scope, .canvas(canvas))
        XCTAssertEqual(parse("改短", canvas: canvas, selectedBlock: block).scope, .block(block))
        XCTAssertTrue(parse("改短", canvas: canvas).isEditing)
        XCTAssertFalse(parse("改短").isEditing)
    }

    // MARK: - 长文不拆引用

    func testWholeLongTextIsNotSplitByEmbeddedURL() {
        let body = "# 标题\n\n" + String(repeating: "正文内容。", count: 40) + "\n\n见 https://example.com/a"
        let out = parse(body)
        XCTAssertEqual(out.sources.count, 1)
        guard case .longText(let text) = out.sources[0] else { return XCTFail("\(out.sources)") }
        XCTAssertEqual(text, body, "粘进来的整篇长文不做引用抽取，否则正文会被挖烂")
        XCTAssertEqual(out.instruction, "")
    }
}
