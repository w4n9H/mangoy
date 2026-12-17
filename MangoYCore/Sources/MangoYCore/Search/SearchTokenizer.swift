import Foundation

/// P4 §4.1 检索切词：NFKC 式归一化 + 中文按相邻二字 bigram + 拉丁按词。
/// 纯函数、无依赖，索引与查询共用同一套口径 —— 两边口径一旦分叉，检索就会"明明有却搜不到"。
public enum SearchTokenizer {
    /// 归一化后的完整串（全角→半角、英文小写、空白折叠）——查询回退 LIKE 也用它。
    public static func normalize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var lastWasSpace = false
        for raw in text.unicodeScalars {
            let scalar = foldWidth(raw)
            if scalar.properties.isWhitespace {
                if !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            lastWasSpace = false
            if isWordScalar(scalar) {
                for lower in String(scalar).lowercased().unicodeScalars { out.append(lower) }
            } else {
                out.append(scalar)
            }
        }
        return String(out).trimmingCharacters(in: .whitespaces)
    }

    /// 切词：CJK 连续段切相邻二字 bigram（孤立单字保留单字 token），
    /// 拉丁/数字成词小写；标点与空白只当分隔符，不产生跨段 bigram。
    public static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var cjkRun: [Unicode.Scalar] = []
        var word: [Unicode.Scalar] = []

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            if cjkRun.count == 1 {
                result.append(String(cjkRun[0]))
            } else {
                for index in 0..<(cjkRun.count - 1) {
                    result.append(String(cjkRun[index]) + String(cjkRun[index + 1]))
                }
            }
            cjkRun.removeAll(keepingCapacity: true)
        }
        func flushWord() {
            guard !word.isEmpty else { return }
            result.append(String(String.UnicodeScalarView(word)).lowercased())
            word.removeAll(keepingCapacity: true)
        }

        for raw in text.unicodeScalars {
            let scalar = foldWidth(raw)
            if isCJK(scalar) {
                flushWord()
                cjkRun.append(scalar)
            } else if isWordScalar(scalar) {
                flushCJK()
                word.append(scalar)
            } else {
                flushCJK()
                flushWord()
            }
        }
        flushCJK()
        flushWord()
        return result
    }

    /// 写进 `blocks_fts.tokens` 的检索串
    public static func indexString(_ text: String) -> String {
        tokens(text).joined(separator: " ")
    }

    /// 单个字（一个汉字或一个拉丁字母/数字）不走 FTS，回退 LIKE：
    /// 索引里 CJK 只有二字 bigram，单字 token 只在孤立单字时才出现，FTS 必然漏。
    public static func isShortQuery(_ query: String) -> Bool {
        let compact = normalize(query).replacingOccurrences(of: " ", with: "")
        return compact.count <= 1
    }

    /// FTS5 MATCH 表达式：AND 连接、每个 token 用双引号包成短语（token 本身不含引号/引号已被当分隔符）。
    /// 拉丁词/数字用前缀匹配（`"deep"*` 能命中 `deepseek`），中文 bigram 保持精确。
    static func matchExpression(for query: String) -> String? {
        let parts = tokens(query)
        guard !parts.isEmpty else { return nil }
        return parts.map(termExpression).joined(separator: " AND ")
    }

    /// P5.1 召回用：OR 连接（召回要宽，过闸交给 LLM 相关性筛选）；去重保持顺序。
    static func orMatchExpression(for query: String) -> String? {
        var seen = Set<String>()
        var parts: [String] = []
        for token in tokens(query) where seen.insert(token).inserted {
            parts.append(termExpression(token))
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " OR ")
    }

    /// 单个 token 的 FTS 项：纯 ASCII 字母/数字（拉丁词、数字）加 `*` 前缀匹配，CJK bigram 原样精确。
    private static func termExpression(_ token: String) -> String {
        let isLatinWord = !token.isEmpty && token.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil)
        }
        return isLatinWord ? "\"\(token)\"*" : "\"\(token)\""
    }

    // MARK: - 字符分类

    private static func foldWidth(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let value = scalar.value
        if value == 0x3000 { return " " }
        if value >= 0xFF01 && value <= 0xFF5E, let folded = Unicode.Scalar(value - 0xFEE0) {
            return folded
        }
        return scalar
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        guard !isCJK(scalar) else { return false }
        let v = scalar.value
        if (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) { return true }
        // 带重音的拉丁字母等也算词内字符；符号/标点不算
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)     // CJK 统一表意
            || (v >= 0x3400 && v <= 0x4DBF)     // 扩展 A
            || (v >= 0xF900 && v <= 0xFAFF)     // 兼容表意
            || (v >= 0x3040 && v <= 0x30FF)     // 平假名/片假名
            || (v >= 0xAC00 && v <= 0xD7AF)     // 谚文音节
    }
}
