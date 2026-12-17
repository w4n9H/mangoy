import XCTest
@testable import MangoYCore

/// 输入条只做一件事：抽出原话里**真实存在**的本机文档路径，当 `PathGate` 授权根。
/// 不再判"网页 / 文档 / 长文 / 主题" —— 那交给模型自己看原话决定。**纯函数、不碰真实磁盘**。
final class InputParserTests: XCTestCase {

    private func roots(_ raw: String, exists: @escaping (String) -> Bool = { _ in true }) -> [URL] {
        InputParser.localRoots(in: raw, fileExists: exists)
    }

    func testExistingFilePathBecomesRoot() {
        let out = roots("分析一下 /x/y.md 这个文件", exists: { $0 == "/x/y.md" })
        XCTAssertEqual(out, [URL(fileURLWithPath: "/x/y.md")])
    }

    func testMissingFilePathIsNotARoot() {
        let out = roots("分析一下 /x/y.md 这个文件", exists: { _ in false })
        XCTAssertTrue(out.isEmpty, "不存在的路径不该成为授权根")
    }

    func testTildePathIsExpandedBeforeCheckingExistence() {
        let expanded = ("~/notes/a.md" as NSString).expandingTildeInPath
        let out = roots("读 ~/notes/a.md", exists: { $0 == expanded })
        XCTAssertEqual(out, [URL(fileURLWithPath: expanded)])
    }

    func testPathInsideURLIsNotARoot() {
        let out = roots("看看 https://example.com/a.md", exists: { _ in true })
        XCTAssertTrue(out.isEmpty, "URL 里的 /a.md 是网址的一部分，不是本地路径")
    }

    func testMultiplePathsKeepAppearanceOrderAndDedupe() {
        let out = roots("对比 /x/a.md 和 /x/b.txt 以及 /x/a.md", exists: { _ in true })
        XCTAssertEqual(out, [URL(fileURLWithPath: "/x/a.md"), URL(fileURLWithPath: "/x/b.txt")])
    }

    func testPastedLongTextDoesNotMinePaths() {
        let body = "# 标题\n\n- 第一条\n- 第二条\n\n" + String(repeating: "正文内容。", count: 40)
            + "\n\n见 /x/y.md"
        XCTAssertTrue(roots(body, exists: { _ in true }).isEmpty, "整串长文不做抽取，别把正文挖烂")
    }

    func testShortTextWithoutSuffixIsNotARoot() {
        XCTAssertTrue(roots("分析一下 /x/y", exists: { _ in true }).isEmpty)
    }
}
