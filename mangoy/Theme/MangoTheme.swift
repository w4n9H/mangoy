import AppKit
import SwiftUI

/// P6.1a：MangoY 主题 token 的唯一入口。
///
/// 浅色 = 鲸白纸 + 鲸蓝（DeepSeek 小肥鱼风格）；深色 = 深海墨蓝 + 亮鲸蓝。
/// 所有颜色都是浅 / 深成对的动态色（跟随 `NSApp` 外观，切浅 / 深立即生效）。
/// 视图里不要写裸色值 / 裸字号 / 裸圆角——改主题只改 `Theme/` 与 `BlockAppearance.swift`。
enum MangoTheme {

    // MARK: - 色值解析

    /// 浅 / 深成对的动态色。`BlockAppearance` 的显式 `dark` 分支也可复用。
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }

    private static func adaptive(light: UInt32, lightAlpha: CGFloat,
                                 dark: UInt32, darkAlpha: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    /// 悬停 / 选中叠加层：黑 / 白低透明度，落在任何纸 / 卡 / 井上都成立（不用固定实色）。
    private static func overlay(dark: CGFloat, light: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDark ? NSColor(white: 1, alpha: dark) : NSColor(white: 0, alpha: light)
        })
    }

    // MARK: - Surfaces

    /// 窗口 / 内容页底（冷纸白，不是纯白）
    static let bgBase = adaptive(light: 0xF6F7FB, dark: 0x0B0D14)
    /// 左栏 / 右栏
    static let bgSidebar = adaptive(light: 0xEEF1F8, dark: 0x0E111B)
    /// 画布纸面（比左栏亮、比块卡暗一档）
    static let canvasPaper = adaptive(light: 0xF8FAFE, dark: 0x10131D)
    /// 卡片 / 浮层 / 输入条 / 设置卡
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x151A26)
    /// 卡内次级面 / 表头 / 步进条 / 工具条
    static let surfaceRaised = adaptive(light: 0xF1F4FA, dark: 0x1B2130)
    /// 搜索框 / 字段井 / 胶囊控件底
    static let inputWell = adaptive(light: 0xEEF2FA, dark: 0x121725)

    // MARK: - 交互态 / 边界

    static let hover = overlay(dark: 0.07, light: 0.05)
    static let selected = adaptive(light: 0x4D6BFE, lightAlpha: 0.10, dark: 0x6D8BFF, darkAlpha: 0.16)
    static let border = adaptive(light: 0x131722, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.10)
    static let divider = adaptive(light: 0x131722, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.07)

    // MARK: - Accent（鲸蓝）

    /// 鲸蓝：图标 / 选中描边 / 链接 / 品牌标识
    static let accent = adaptive(light: 0x4D6BFE, dark: 0x6D8BFF)
    /// 主操作填充 / 小号链接文字（浅色白字 5.56:1、on accentSoft 4.80:1；深色配 `onAccent` 深字 6.27:1）
    static let accentAction = adaptive(light: 0x3056F5, dark: 0x6D8BFF)
    /// 胶囊选中底 / 徽标底 / 淡蓝气泡
    static let accentSoft = adaptive(light: 0xE9EEFF, dark: 0x1B2440)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x0B0D14)
    static let userBubble = adaptive(light: 0xEAF0FF, dark: 0x18233D)
    /// 思考强度滑轨（ModelPicker）：蓝 → 紫 → 粉，越高越靠右
    static let railStart = adaptive(light: 0x5068F0, dark: 0x6D8BFF)
    static let railMid = adaptive(light: 0x8C63E8, dark: 0xA58BFF)
    static let railEnd = adaptive(light: 0xD77BC8, dark: 0xE9A8DD)

    // MARK: - Text

    static let textPrimary = adaptive(light: 0x131722, dark: 0xEEF1F8)
    static let textSecondary = adaptive(light: 0x4E586B, dark: 0xA8B1C4)
    /// 元信息 / 时间 / 计数（全底 ≥4.5:1）
    static let textTertiary = adaptive(light: 0x616B7F, dark: 0x8590A5)
    /// 占位符 / 装饰性图标 / 禁用字（仅非正文）
    static let textMuted = adaptive(light: 0x7F889B, dark: 0x6B768B)

    // MARK: - Semantic

    static let success = adaptive(light: 0x16794F, dark: 0x3ECF8E)
    static let warning = adaptive(light: 0xA25F0E, dark: 0xF0B35C)
    static let danger = adaptive(light: 0xC43D4A, dark: 0xF07A8A)
    static var successSoft: Color { success.opacity(0.12) }
    static var warningSoft: Color { warning.opacity(0.12) }
    static var dangerSoft: Color { danger.opacity(0.12) }

    // MARK: - Block tint（P6 §3.2 块 tint 重画：降饱和往后纸 / 墨蓝里退）

    enum Block {
        static let plainSurface = adaptive(light: 0xFFFFFF, dark: 0x171C29)
        static let plainBorder = adaptive(light: 0xDFE4F0, dark: 0x2A3142)
        static let plainAccent = adaptive(light: 0x8A8F98, dark: 0x9AA0A8)

        static let sandSurface = adaptive(light: 0xF7F1E6, dark: 0x2A261D)
        static let sandBorder = adaptive(light: 0xE4D8C2, dark: 0x423A29)
        static let sandAccent = adaptive(light: 0xA98240, dark: 0xD8B36A)

        static let sageSurface = adaptive(light: 0xEDF3EC, dark: 0x1C2A24)
        static let sageBorder = adaptive(light: 0xD2DFD1, dark: 0x2E4238)
        static let sageAccent = adaptive(light: 0x5F8C5A, dark: 0x8FBF88)

        static let roseSurface = adaptive(light: 0xF9EEF2, dark: 0x2C1F28)
        static let roseBorder = adaptive(light: 0xEBD3DC, dark: 0x45303D)
        static let roseAccent = adaptive(light: 0xC0708A, dark: 0xE09AAE)

        static let skySurface = adaptive(light: 0xEAF2FC, dark: 0x18263A)
        static let skyBorder = adaptive(light: 0xCDDEEF, dark: 0x28405A)
        static let skyAccent = adaptive(light: 0x4A7FB5, dark: 0x7FB3E0)

        static let violetSurface = adaptive(light: 0xF1EEFB, dark: 0x221E36)
        static let violetBorder = adaptive(light: 0xDCD2F2, dark: 0x383254)
        static let violetAccent = adaptive(light: 0x7B62B8, dark: 0xB2A0E8)

        /// 代码 / 引述：两套外观都深底浅字，块形状的语义不随外观翻转
        static let codeSurface = adaptive(light: 0x1F2430, dark: 0x1F2430)
        static let codeBorder = adaptive(light: 0x333B4B, dark: 0x3E4759)
        static let codeAccent = adaptive(light: 0x9AA0A8, dark: 0x9AA0A8)
        static let codeText = adaptive(light: 0xEDEFF5, dark: 0xEDEFF5)
    }

    // MARK: - Layout

    enum Spacing {
        static let space1: CGFloat = 4
        static let space2: CGFloat = 8
        static let space3: CGFloat = 12
        static let space4: CGFloat = 16
        static let space5: CGFloat = 20
        static let space6: CGFloat = 24
    }

    enum Radius {
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 12
        static let xl: CGFloat = 16
        /// 输入卡大圆角（对齐 MangoX `radiusComposer`）
        static let composer: CGFloat = 22
    }

    enum Metric {
        static let hairline: CGFloat = 1
        static let controlHeight: CGFloat = 28
        // 设置窗（P6.1a：800×400 → 900×680）
        static let settingsWindowWidth: CGFloat = 900
        static let settingsWindowHeight: CGFloat = 680
        static let settingsSidebarWidth: CGFloat = 188
        static let settingsPadding: CGFloat = 24
        static let settingsCardSpacing: CGFloat = 16
        static let cardPadding: CGFloat = 16
        static let cardRadius: CGFloat = 12
    }

    enum Motion {
        static let fast: Animation = .easeInOut(duration: 0.15)
        static let med: Animation = .easeInOut(duration: 0.25)

        /// P6 §5：系统开了「减弱动态效果」时全部即时，不做过渡动画。
        @MainActor
        static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

        @MainActor
        static func run(_ animation: Animation, _ body: () -> Void) {
            if reduceMotion {
                body()
            } else {
                withAnimation(animation, body)
            }
        }
    }

    // MARK: - Shadow

    static var shadowFloat: Color {
        adaptive(light: 0x000000, lightAlpha: 0.08, dark: 0x000000, darkAlpha: 0.35)
    }
    static let shadowFloatRadius: CGFloat = 16
    static let shadowFloatY: CGFloat = 4
}

private extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}
