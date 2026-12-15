import AppKit
import SwiftUI
import MangoYCore

/// P5.1b：提问结果区（搜索面「提问」页签）。
/// 只读内存里的 `RAGAnswer`：回答 [n] 可点回来源块、冲突并列、引用带真实字段、拒答给固定文案与相近内容。
struct AskResultView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var copied = false

    var body: some View {
        Group {
            switch model.askPhase {
            case .idle:
                idleView
            case .retrieving, .answering:
                progressView
            case .done(let answer):
                doneView(answer)
            case .failed(let message):
                failedView(message)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 空态 / 进度 / 失败

    private var idleView: some View {
        VStack(spacing: 8) {
            Image(systemName: "text.magnifyingglass")
                .font(MangoType.title)
                .foregroundStyle(MangoTheme.textTertiary)
            Text("问这个库")
                .font(MangoType.section)
                .foregroundStyle(MangoTheme.textPrimary)
            Text("提问会检索全部可读画布的块正文，回答只依据库里的内容，并标出每一条来源 · 回答不会写入画布")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("召回数、阈值、模型可在 设置 → 库内问答 调整")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var progressView: some View {
        let text: String = {
            if case .answering = model.askPhase { return "正在整理回答…" }
            return "正在从 \(model.askCanvasCount) 张画布里找相关段落…"
        }()
        return HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(MangoType.body)
                .foregroundStyle(MangoTheme.textSecondary)
            Spacer()
            Button("取消") { model.cancelAsk() }
                .font(MangoType.meta)
                .fixedSize()
        }
        .padding(.top, 18)
    }

    private func failedView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.warning)
                Text("提问没有完成")
                    .font(MangoType.section)
                    .foregroundStyle(MangoTheme.textPrimary)
            }
            Text(message)
                .font(MangoType.body)
                .foregroundStyle(MangoTheme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("重试") { model.submitAsk() }
                    .fixedSize()
                Text("输入已保留")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textTertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.md).fill(MangoTheme.warningSoft))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
            .strokeBorder(MangoTheme.warning.opacity(0.28), lineWidth: MangoTheme.Metric.hairline))
        .padding(.top, 16)
    }

    // MARK: - 结果板

    private func doneView(_ answer: RAGAnswer) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                scopeLine(answer)
                if answer.verdict == .answered {
                    answeredBody(answer)
                } else {
                    refusedBody(answer)
                }
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func scopeLine(_ answer: RAGAnswer) -> some View {
        var text = "在 \(answer.scopeSummary) 中检索 · 索引更新于刚刚"
        if let name = model.askTagName {
            text += " · 标签：\(name)"
        }
        let config = model.askConfig
        text += " · 按关键词检索"
        if !config.gateEnabled {
            text += " · 相关性筛选已关闭"
        }
        return Text(text)
            .font(MangoType.meta)
            .foregroundStyle(MangoTheme.textTertiary)
    }

    // MARK: - answered

    @ViewBuilder
    private func answeredBody(_ answer: RAGAnswer) -> some View {
        Text(styledAnswer(answer))
            .font(MangoType.reading)
            .foregroundStyle(MangoTheme.textPrimary)
            .lineSpacing(MangoType.readingLineSpacing)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == "mangoy-citation", let number = Int(url.lastPathComponent),
                   let citation = answer.citations.first(where: { $0.index == number }) {
                    open(citation)
                }
                return .handled
            })

        if !answer.conflicts.isEmpty {
            conflictsCard(answer.conflicts, citations: answer.citations)
        }
        if !answer.citations.isEmpty {
            citationList(answer.citations, question: answer.question)
        }
        footer(answer)
    }

    private func styledAnswer(_ answer: RAGAnswer) -> AttributedString {
        let raw = answer.answer
        guard let regex = try? NSRegularExpression(pattern: "\\[(\\d+)\\]") else {
            return AttributedString(raw)
        }
        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        var out = AttributedString()
        var cursor = 0
        for match in matches {
            guard match.range.location >= cursor, match.numberOfRanges >= 2 else { continue }
            if match.range.location > cursor {
                out += AttributedString(ns.substring(
                    with: NSRange(location: cursor, length: match.range.location - cursor)
                ))
            }
            let token = ns.substring(with: match.range)
            let number = Int(ns.substring(with: match.range(at: 1))) ?? 0
            var piece = AttributedString(token)
            piece.foregroundColor = MangoTheme.accentAction
            piece.backgroundColor = MangoTheme.accentSoft
            piece.font = .system(size: 14, weight: .semibold)
            if answer.citations.contains(where: { $0.index == number }) {
                piece.link = URL(string: "mangoy-citation://cite/\(number)")
            }
            out += piece
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            out += AttributedString(ns.substring(from: cursor))
        }
        return out
    }

    private func conflictsCard(_ conflicts: [RAGConflict], citations: [Citation]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.warning)
                Text("来源之间有冲突，未合并")
                    .font(MangoType.section)
                    .foregroundStyle(MangoTheme.textPrimary)
            }
            ForEach(Array(conflicts.enumerated()), id: \.offset) { _, conflict in
                HStack(alignment: .top, spacing: 6) {
                    Text(conflict.summary)
                        .font(MangoType.body)
                        .foregroundStyle(MangoTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    citationChips(conflict.citations, citations: citations)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.md).fill(MangoTheme.warningSoft))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
            .strokeBorder(MangoTheme.warning.opacity(0.25), lineWidth: MangoTheme.Metric.hairline))
    }

    private func citationChips(_ numbers: [Int], citations: [Citation]) -> some View {
        HStack(spacing: 4) {
            ForEach(numbers, id: \.self) { number in
                if let citation = citations.first(where: { $0.index == number }) {
                    Button("[\(number)]") { open(citation) }
                        .buttonStyle(.plain)
                        .font(MangoType.metaMedium)
                        .foregroundStyle(MangoTheme.accentAction)
                        .help("跳到来源块")
                }
            }
        }
    }

    private func citationList(_ citations: [Citation], question: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("来源")
                .font(MangoType.section)
                .foregroundStyle(MangoTheme.textPrimary)
            ForEach(citations, id: \.index) { citation in
                citationRow(citation, question: question)
            }
        }
    }

    private func citationRow(_ citation: Citation, question: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                open(citation)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text("[\(citation.index)]")
                            .font(MangoType.mono(11, weight: .semibold))
                            .foregroundStyle(MangoTheme.accentAction)
                        Image(systemName: "rectangle.on.rectangle")
                            .font(MangoType.micro)
                            .foregroundStyle(MangoTheme.textTertiary)
                        Text(citation.canvasTitle)
                            .font(MangoType.meta)
                            .foregroundStyle(MangoTheme.textTertiary)
                            .lineLimit(1)
                        if let title = citation.blockTitle, !title.isEmpty {
                            Text("· \(title)")
                                .font(MangoType.meta)
                                .foregroundStyle(MangoTheme.textTertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(highlighted(citation.snippet, question: question))
                        .font(MangoType.body)
                        .foregroundStyle(MangoTheme.textPrimary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("跳到来源块")

            if let source = citation.source {
                sourceLine(source)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.md).fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
    }

    private func sourceLine(_ source: CitationSource) -> some View {
        HStack(spacing: 6) {
            Text("来源：\(sourceSummary(source))")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .lineLimit(1)
            if let url = openableSourceURL(source) {
                Button("打开来源") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.link)
                    .font(MangoType.meta)
                    .tint(MangoTheme.accentAction)
                    .fixedSize()
            }
            Spacer(minLength: 0)
        }
    }

    private func sourceSummary(_ source: CitationSource) -> String {
        var parts = [source.title]
        if let raw = source.url, let url = URL(string: raw), let host = url.host, !host.isEmpty {
            parts.append(host)
        }
        parts.append(Self.dateString(source.capturedAt))
        return parts.joined(separator: " · ")
    }

    private func openableSourceURL(_ source: CitationSource) -> URL? {
        guard let raw = source.url else { return nil }
        return try? UrlGuard.validate(raw)
    }

    private func footer(_ answer: RAGAnswer) -> some View {
        let modelName = answer.model.flatMap { DeepSeekClient.Model(rawValue: $0)?.displayName }
            ?? answer.model ?? "模型"
        var parts = [
            "回答由 \(modelName) 生成",
            "仅依据库内 \(answer.citations.count) 段内容"
        ]
        if let gate = answer.gate {
            parts.append(model.askConfig.gateEnabled
                ? "相关性筛选 \(gate.judged)→\(gate.kept) 段"
                : "相关性筛选已关闭")
        }
        return HStack(spacing: 10) {
            Text(parts.joined(separator: " · "))
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(copied ? "已复制" : "复制回答") { copyAnswer(answer) }
                .font(MangoType.meta)
                .foregroundStyle(copied ? MangoTheme.success : MangoTheme.accentAction)
                .fixedSize()
        }
        .padding(.top, 2)
    }

    private func copyAnswer(_ answer: RAGAnswer) {
        var lines: [String] = [answer.answer]
        if !answer.citations.isEmpty {
            lines.append("")
            lines.append("来源：")
            for citation in answer.citations {
                var head = "[\(citation.index)] \(citation.canvasTitle)"
                if let title = citation.blockTitle, !title.isEmpty { head += " · \(title)" }
                lines.append(head)
                lines.append(citation.snippet)
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }

    // MARK: - refused

    @ViewBuilder
    private func refusedBody(_ answer: RAGAnswer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.textTertiary)
                Text("没有足够依据")
                    .font(MangoType.title)
                    .foregroundStyle(MangoTheme.textPrimary)
            }
            Text(answer.answer)
                .font(MangoType.reading)
                .foregroundStyle(MangoTheme.textSecondary)
                .lineSpacing(MangoType.readingLineSpacing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            refusalActions(answer)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .fill(MangoTheme.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))

        if !answer.nearby.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("找到的相近内容（未生成回答）")
                    .font(MangoType.section)
                    .foregroundStyle(MangoTheme.textPrimary)
                Text("以下为原文片段，未生成回答")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textTertiary)
                ForEach(answer.nearby, id: \.index) { item in
                    nearbyRow(item, question: answer.question)
                }
            }
        }

        if let gate = answer.gate {
            Text("相关性筛选：\(gate.judged) 段候选中保留 \(gate.kept) 段 · 阈值 \(gate.threshold)")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .monospacedDigit()
        }
    }

    @ViewBuilder
    private func refusalActions(_ answer: RAGAnswer) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if answer.reason == .noHits {
                Text("· 可放宽读取范围、去掉标签筛选，或换个问法")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
            } else {
                Text("· \(RAGCopy.followUpHint)")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
            }
            if let tag = model.searchTag, let name = model.store.state.tags[tag]?.name {
                Button("去掉标签「\(name)」筛选") { model.toggleSearchTag(tag) }
                    .buttonStyle(.link)
                    .font(MangoType.meta)
                    .tint(MangoTheme.accentAction)
                    .fixedSize()
            }
            if !model.searchIncludeArchived {
                Button("把归档画布也纳入") { model.setSearchIncludeArchived(true) }
                    .buttonStyle(.link)
                    .font(MangoType.meta)
                    .tint(MangoTheme.accentAction)
                    .fixedSize()
            }
        }
    }

    private func nearbyRow(_ citation: Citation, question: String) -> some View {
        Button {
            open(citation)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text("[\(citation.index)]")
                        .font(MangoType.mono(10, weight: .semibold))
                        .foregroundStyle(MangoTheme.textSecondary)
                    Image(systemName: "rectangle.on.rectangle")
                        .font(MangoType.micro)
                        .foregroundStyle(MangoTheme.textTertiary)
                    Text(citation.canvasTitle)
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textTertiary)
                        .lineLimit(1)
                    if let title = citation.blockTitle, !title.isEmpty {
                        Text("· \(title)")
                            .font(MangoType.meta)
                            .foregroundStyle(MangoTheme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                Text(highlighted(citation.snippet, question: question))
                    .font(MangoType.body)
                    .foregroundStyle(MangoTheme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.md).fill(MangoTheme.surface))
            .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
                .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 通用

    /// 跳转前先查块仍在（来源块可能已被删）：不在就提示，不跳错位置。
    private func open(_ citation: Citation) {
        guard model.store.block(citation.block) != nil else {
            model.flash("来源块已不存在")
            return
        }
        model.jump(to: citation.block, on: citation.canvas)
    }

    /// 命中词（与 P4 搜索同切词口径）用强调色加粗，其余保持正文色。
    private func highlighted(_ text: String, question: String) -> AttributedString {
        let tokens = SearchTokenizer.tokens(question).filter { !$0.isEmpty }
        guard !tokens.isEmpty, !text.isEmpty else { return AttributedString(text) }
        let ns = text as NSString
        var ranges: [NSRange] = []
        for token in tokens {
            var search = NSRange(location: 0, length: ns.length)
            while search.length > 0 {
                let found = ns.range(of: token, options: [.caseInsensitive], range: search)
                if found.location == NSNotFound { break }
                ranges.append(found)
                let next = found.location + max(found.length, 1)
                if next >= ns.length { break }
                search = NSRange(location: next, length: ns.length - next)
            }
        }
        guard !ranges.isEmpty else { return AttributedString(text) }
        ranges.sort { $0.location < $1.location }
        var merged: [NSRange] = []
        for range in ranges {
            if let last = merged.last, range.location <= last.location + last.length {
                let end = max(last.location + last.length, range.location + range.length)
                merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                merged.append(range)
            }
        }
        var out = AttributedString()
        var cursor = 0
        for range in merged {
            if range.location > cursor {
                out += AttributedString(ns.substring(
                    with: NSRange(location: cursor, length: range.location - cursor)
                ))
            }
            var piece = AttributedString(ns.substring(with: range))
            piece.font = .system(size: 13, weight: .semibold)
            piece.foregroundColor = MangoTheme.accentAction
            piece.backgroundColor = MangoTheme.accentSoft
            out += piece
            cursor = range.location + range.length
        }
        if cursor < ns.length {
            out += AttributedString(ns.substring(from: cursor))
        }
        return out
    }

    private static func dateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
