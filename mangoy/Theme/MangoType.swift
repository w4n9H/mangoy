import SwiftUI

/// P6.1a：字体 token。全局只用这一套字阶（7 档 + 等宽），不再在视图里写裸字号。
///
/// 规则（P6 §3.3）：正文 13、长阅读 14 / 1.62 行高；最小 10 只给徽标 / 快捷键；
/// `meta` 11 承担说明与辅助信息；不用 7–9 号字，不用斜体做强调。
enum MangoType {
    /// 22 semibold：空态大标题 / 关于标题
    static let display = Font.system(size: 22, weight: .semibold)
    /// 15 semibold：页面 / 面板标题、画布标题胶囊
    static let title = Font.system(size: 15, weight: .semibold)
    /// 13 semibold：卡头、答案小标题、行标题
    static let section = Font.system(size: 13, weight: .semibold)
    /// 13 regular：界面正文、输入框
    static let body = Font.system(size: 13)
    /// 14 regular：提问回答正文、长说明（配 `readingLineSpacing`）
    static let reading = Font.system(size: 14)
    /// 12 medium：按钮、标签页、行内次级
    static let ui = Font.system(size: 12, weight: .medium)
    /// 12 regular：行内次级说明
    static let uiRegular = Font.system(size: 12)
    /// 11 regular：说明文字、表头、辅助信息
    static let meta = Font.system(size: 11)
    /// 11 medium：来源应用等需要一点强调的元信息
    static let metaMedium = Font.system(size: 11, weight: .medium)
    /// 10 medium：仅徽标 / 计数 / 快捷键（禁止成段文案）
    static let micro = Font.system(size: 10, weight: .medium)
    /// 10 regular：徽标内数字等
    static let microRegular = Font.system(size: 10)

    /// 长阅读行距（P6 §3.3：14 / 1.62 ≈ 6pt 额外行距）
    static let readingLineSpacing: CGFloat = 6

    /// 等宽：代码、路径、口令、调用记录数字
    static func mono(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
