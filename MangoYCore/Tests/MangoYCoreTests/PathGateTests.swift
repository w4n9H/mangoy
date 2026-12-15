import XCTest
@testable import MangoYCore

/// P2a §9 第 8 条：访问闸 + 本地文件工具。用临时目录，**不联网**。
final class PathGateTests: XCTestCase {

    private var base: URL!
    private var root: URL!
    private var outside: URL!
    private var home: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("mangoy-p2a-\(UUID().uuidString)")
        root = base.appendingPathComponent("root")
        outside = base.appendingPathComponent("outside")
        home = base.appendingPathComponent("home")
        for dir in [root!, outside!, home!] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private var gate: PathGate { PathGate(roots: [root], home: home) }
    private var tools: LocalTools { LocalTools(gate: gate) }

    private func write(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func failure(_ body: () throws -> String) -> ToolFailure? {
        do {
            _ = try body()
            return nil
        } catch let error as ToolFailure {
            return error
        } catch {
            return nil
        }
    }

    // MARK: - 闸

    func testOutsideRootIsRejected() throws {
        try write(outside.appendingPathComponent("a.md"), "外面的文件")
        let out = failure { try tools.read(path: outside.appendingPathComponent("a.md").path) }
        XCTAssertEqual(out?.code, .outsideRoot)
    }

    func testSSHPrivateKeyIsSensitive() throws {
        let key = root.appendingPathComponent(".ssh/id_rsa")
        try write(key, "-----BEGIN OPENSSH PRIVATE KEY-----")
        let out = failure { try tools.read(path: key.path) }
        XCTAssertEqual(out?.code, .sensitivePath, "私钥绝不能被读出来发给模型")
    }

    func testEnvFileIsSensitive() throws {
        let env = root.appendingPathComponent(".env.local")
        try write(env, "KEY=secret")
        XCTAssertEqual(failure { try tools.read(path: env.path) }?.code, .sensitivePath)
    }

    func testSymlinkEscapingRootIsRejected() throws {
        let link = root.appendingPathComponent("etc-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc"))
        let out = failure { try tools.read(path: link.appendingPathComponent("hosts").path) }
        XCTAssertEqual(out?.code, .outsideRoot, "符号链接解析后跑到根外了")
    }

    func testBinaryWithNULIsNotText() throws {
        let file = root.appendingPathComponent("bin.dat")
        try Data([0x41, 0x00, 0x42, 0x00]).write(to: file)
        XCTAssertEqual(failure { try tools.read(path: file.path) }?.code, .notText)
    }

    func testFileOverOneMegabyteIsTooLarge() throws {
        let file = root.appendingPathComponent("big.md")
        try String(repeating: "字", count: 500_000).write(to: file, atomically: true, encoding: .utf8) // ≈1.5MB
        XCTAssertEqual(failure { try tools.read(path: file.path) }?.code, .tooLarge)
    }

    func testMissingFileIsNotFound() {
        XCTAssertEqual(failure { try tools.read(path: root.appendingPathComponent("nope.md").path) }?.code, .notFound)
    }

    func testForbiddenRootIsIgnoredEvenIfRequested() {
        let realHome = URL(fileURLWithPath: NSHomeDirectory())
        let g = PathGate(roots: [URL(fileURLWithPath: "/"), realHome,
                                 realHome.appendingPathComponent("Library"),
                                 URL(fileURLWithPath: "/System")], home: realHome)
        XCTAssertTrue(g.roots.isEmpty, "`/`、`~`、`~/Library`、`/System` 不允许当授权根：\(g.roots)")
    }

    func testRelativePathUsesHomeAsRoot() throws {
        let file = home.appendingPathComponent("notes/a.md")
        try write(file, "相对路径的文件")
        let g = PathGate(roots: [file], home: home)
        let resolved = try g.resolve("notes/a.md")
        XCTAssertEqual(resolved.standardizedFileURL.path, file.standardizedFileURL.path)
    }

    // MARK: - read / ls / grep

    func testReadReportsTotalAndRemainingLines() throws {
        let file = root.appendingPathComponent("long.md")
        try write(file, (1...1200).map { "第 \($0) 行" }.joined(separator: "\n"))
        let out = try tools.read(path: file.path)
        XCTAssertTrue(out.contains("共 1200 行"), out.prefix(120).description)
        XCTAssertTrue(out.contains("显示 1–400"))
        XCTAssertTrue(out.contains("还有 800 行"))
        XCTAssertTrue(out.contains("400: 第 400 行"))
    }

    func testReadOffsetContinues() throws {
        let file = root.appendingPathComponent("long.md")
        try write(file, (1...1200).map { "第 \($0) 行" }.joined(separator: "\n"))
        let out = try tools.read(path: file.path, offset: 401, limit: 10)
        XCTAssertTrue(out.contains("显示 401–410"), out.prefix(120).description)
        XCTAssertTrue(out.contains("还有 790 行"))
    }

    func testLsListsOneLevelWithTypes() throws {
        try write(root.appendingPathComponent("a.md"), "a")
        try DirectoryCreate(root.appendingPathComponent("notes"))
        let out = try tools.ls(path: root.path)
        XCTAssertTrue(out.contains("a.md (file"), out)
        XCTAssertTrue(out.contains("notes/ (dir)"), out)
        XCTAssertFalse(out.contains("notes/") && out.contains("nested"), "ls 不递归")
    }

    func testGrepScansOnlyMarkdownAndTxt() throws {
        try write(root.appendingPathComponent("a.md"), "第一行\nneedle 在这里\n第三行")
        try write(root.appendingPathComponent("b.json"), #"{"k":"needle"}"#)
        let out = try tools.grep(path: root.path, pattern: "needle")
        XCTAssertTrue(out.contains("a.md:2: needle 在这里"), out)
        XCTAssertFalse(out.contains("b.json"), "grep 只扫 .md/.txt")
        XCTAssertTrue(out.contains("命中 1 处"), out)
    }

    private func DirectoryCreate(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
