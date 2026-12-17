import XCTest
@testable import MangoYCore

/// `create_canvas` JSON 的校验：**只校格式与下标**，内容配额（块数 / 关系数 / 长短）由模型决定。

// MARK: - JSON 拼装

private func sectionJSON(_ text: String, shape: String = "card", tint: String = "plain", role: String = "point") -> String {
    #"{"text":"\#(text)","shape":"\#(shape)","tint":"\#(tint)","role":"\#(role)"}"#
}

private func edgeJSON(_ from: Int, _ to: Int, _ label: String = "supports") -> String {
    #"{"from":\#(from),"to":\#(to),"label":"\#(label)"}"#
}

private func draftJSON(sections: [String],
                       relations: [String],
                       title: String = "并发要点",
                       tags: [String] = ["并发"]) -> String {
    let tagJSON = tags.map { "\"\($0)\"" }.joined(separator: ",")
    return """
    {"title":"\(title)","tags":[\(tagJSON)],"sections":[\(sections.joined(separator: ","))],"relations":[\(relations.joined(separator: ","))]}
    """
}

private func validDraft(sectionCount: Int = 6, relations: [String]? = nil) -> String {
    let sections = (0..<sectionCount).map { sectionJSON("第 \($0 + 1) 块正文") }
    let edges = relations ?? [edgeJSON(0, 1), edgeJSON(1, 2, "extends"), edgeJSON(2, 3, "contrasts")]
    return draftJSON(sections: sections, relations: edges)
}

final class CanvasDraftValidatorTests: XCTestCase {

    func testAcceptsValidDraft() throws {
        let check = CanvasDraftValidator.validate(validDraft())
        XCTAssertTrue(check.isReady)
        XCTAssertTrue(check.issues.isEmpty)
        let draft = try XCTUnwrap(check.draft)
        XCTAssertEqual(draft.title, "并发要点")
        XCTAssertEqual(draft.tags, ["并发"])
        XCTAssertEqual(draft.sections.count, 6)
        let head = try XCTUnwrap(draft.sections.first)
        XCTAssertEqual(head.text, "第 1 块正文")
        XCTAssertEqual(head.shape, .card)
        XCTAssertEqual(head.tint, .plain)
        XCTAssertEqual(head.role, .point)
        XCTAssertEqual(draft.relations, [
            CanvasDraft.Edge(from: 0, to: 1, label: .supports),
            CanvasDraft.Edge(from: 1, to: 2, label: .extends),
            CanvasDraft.Edge(from: 2, to: 3, label: .contrasts),
        ])
    }

    func testKeepsShapeTintRoleFromModel() throws {
        let json = draftJSON(sections: [
            sectionJSON("总起", shape: "quote", tint: "sage", role: "lead"),
            sectionJSON("一", shape: "note", tint: "sand", role: "point"),
            sectionJSON("二", shape: "code", tint: "graphite", role: "citation"),
            sectionJSON("三", shape: "pill", tint: "rose", role: "claim"),
        ], relations: [edgeJSON(0, 1), edgeJSON(1, 2, "cites"), edgeJSON(2, 3, "contrasts")])
        let draft = try XCTUnwrap(CanvasDraftValidator.validate(json).draft)
        XCTAssertEqual(draft.sections.map(\.shape), [.quote, .note, .code, .pill])
        XCTAssertEqual(draft.sections.map(\.tint), [.sage, .sand, .graphite, .rose])
        XCTAssertEqual(draft.sections.map(\.role), [.lead, .point, .citation, .claim])
    }

    func testMissingKeyPointsAtTheExactPath() {
        var sections = (0..<4).map { sectionJSON("第 \($0 + 1) 块") }
        sections[1] = #"{"shape":"card","tint":"plain","role":"point"}"# // 少了 text
        let check = CanvasDraftValidator.validate(draftJSON(sections: sections,
                                                            relations: [edgeJSON(0, 1)]))
        XCTAssertFalse(check.isReady)
        XCTAssertTrue(check.issues.contains(.missingKey("sections[1].text")), "问题清单要给到键路径：\(check.issues)")
    }

    func testWrongTypeIsReported() {
        let json = """
        {"title":123,"tags":["x"],"sections":[\(sectionJSON("a"))],"relations":[]}
        """
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.contains(.wrongType(key: "title", expected: "字符串")), "\(check.issues)")
    }

    func testUnknownEnumValueListsWhatIsAllowed() {
        let json = draftJSON(sections: [sectionJSON("a", shape: "bubble")], relations: [])
        let check = CanvasDraftValidator.validate(json)
        guard case .unknownValue(let key, let got, let allowed)? = check.issues.first(where: {
            if case .unknownValue = $0 { return true }
            return false
        }) else {
            return XCTFail("应该报 unknownValue：\(check.issues)")
        }
        XCTAssertTrue(key.hasSuffix(".shape"))
        XCTAssertEqual(got, "bubble")
        XCTAssertTrue(allowed.contains("card") && allowed.contains("note"))
    }

    func testEmptySectionsIsRejected() {
        let check = CanvasDraftValidator.validate(draftJSON(sections: [], relations: []))
        XCTAssertFalse(check.isReady)
        XCTAssertNil(check.draft)
        XCTAssertTrue(check.issues.contains(.emptySections), "\(check.issues)")
    }

    func testRelationIndexOutOfRange() {
        let json = validDraft(sectionCount: 4, relations: [edgeJSON(0, 1), edgeJSON(3, 9)])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.contains(.relationOutOfRange(from: 3, to: 9, sectionCount: 4)), "\(check.issues)")
        XCTAssertEqual(check.draft?.relations.count, 1, "越界那条要丢掉，留下的那条仍然可用")
    }

    func testSelfLoopIsRejected() {
        let json = validDraft(sectionCount: 4, relations: [edgeJSON(0, 1), edgeJSON(2, 2, "extends")])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.contains(.relationSelfLoop(2)), "\(check.issues)")
    }

    func testDuplicateEdgeIsRejected() {
        let json = validDraft(sectionCount: 4, relations: [edgeJSON(0, 1), edgeJSON(0, 1, "cites")])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.contains(.relationDuplicate(from: 0, to: 1)), "\(check.issues)")
        XCTAssertEqual(check.draft?.relations.count, 1, "重复的只留第一条")
    }

    // MARK: - 不再有的内容配额

    /// 形状由内容决定：一块也能画布，不要求"至少 4 块"。
    func testSingleSectionIsAccepted() {
        let check = CanvasDraftValidator.validate(draftJSON(sections: [sectionJSON("只有一块")], relations: []))
        XCTAssertTrue(check.isReady, "\(check.issues)")
        XCTAssertEqual(check.draft?.sections.count, 1)
    }

    /// 简单内容可以没有关系边：空 relations 不是错误。
    func testEmptyRelationsIsAccepted() {
        let check = CanvasDraftValidator.validate(validDraft(sectionCount: 6, relations: []))
        XCTAssertTrue(check.isReady, "\(check.issues)")
        XCTAssertEqual(check.draft?.relations.count, 0)
    }

    /// 复杂内容 15–20 块：不截断、不合并，全部保留。
    func testTwentySectionsAreAllKept() throws {
        let json = validDraft(sectionCount: 20, relations: [edgeJSON(0, 1), edgeJSON(1, 19, "cites")])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.isReady, "\(check.issues)")
        let draft = try XCTUnwrap(check.draft)
        XCTAssertEqual(draft.sections.count, 20, "20 块不许合并/截断")
        XCTAssertEqual(draft.relations.count, 2)
        XCTAssertEqual(draft.sections[19].text, "第 20 块正文")
    }

    /// 长短也不设硬限：单块 300 字、整张 4000 字都按模型写的原样收下。
    func testLongSectionsAreAcceptedWithoutClamping() throws {
        let long = String(repeating: "字", count: 300)
        var sections = Array(repeating: sectionJSON(long), count: 20)
        sections[0] = sectionJSON("标题 " + long, role: "lead")
        let json = draftJSON(sections: sections, relations: [edgeJSON(0, 1)])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.isReady, "\(check.issues)")
        let draft = try XCTUnwrap(check.draft)
        XCTAssertEqual(draft.sections.count, 20)
        XCTAssertEqual(draft.sections[1].text.count, 300, "本地不截正文")
    }

    /// "多一个键不算错，缺键算错"（§4.2 原文）。
    func testExtraKeysAreNotErrors() throws {
        let json = """
        {"title":"t","tags":["a"],"note":"多给的键","sections":[
          {"text":"a","shape":"card","tint":"plain","role":"point","weight":3},
          \(sectionJSON("b")),\(sectionJSON("c")),\(sectionJSON("d"))
        ],"relations":[\(edgeJSON(0, 1)),\(edgeJSON(1, 2)),\(edgeJSON(2, 3))]}
        """
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.isEmpty, "\(check.issues)")
        XCTAssertEqual(try XCTUnwrap(check.draft).sections.count, 4)
    }

    func testCodeFencesAreStripped() throws {
        let check = CanvasDraftValidator.validate("```json\n" + validDraft() + "\n```")
        XCTAssertTrue(check.isReady, "\(check.issues)")
        XCTAssertEqual(try XCTUnwrap(check.draft).sections.count, 6)
    }

    func testGarbageJSONIsUnreadable() {
        let check = CanvasDraftValidator.validate("<html>gateway</html>")
        XCTAssertNil(check.draft)
        XCTAssertEqual(check.issues.count, 1)
        guard case .unreadableJSON = check.issues[0] else { return XCTFail("\(check.issues)") }
    }

    func testTitleAndTagsAreClampedLocally() throws {
        let longTitle = String(repeating: "标", count: 60)
        let json = draftJSON(sections: (0..<4).map { sectionJSON("第 \($0) 块") },
                             relations: [edgeJSON(0, 1), edgeJSON(1, 2), edgeJSON(2, 3)],
                             title: longTitle,
                             tags: ["一", "二", "三", "四", "五", "六"])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.isReady, "标题/标签超限是本地 clamp：\(check.issues)")
        let draft = try XCTUnwrap(check.draft)
        XCTAssertEqual(draft.title.count, CanvasDraft.maxTitleChars)
        XCTAssertEqual(draft.tags.count, CanvasDraft.maxTags)
    }
}
