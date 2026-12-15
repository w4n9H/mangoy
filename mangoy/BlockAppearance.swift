import SwiftUI
import MangoYCore

/// 块外观的颜色与几何（P1 §7.8 第 2 条）。
///
/// **全部走语义色对**：色值统一在 `MangoTheme.Block`（浅/深成对的动态色），
/// 深色模式下"白底黑字"最刺眼，那是 P1.7 走查里必踩的一条。
/// 颜色值不散在视图里，改块配色只改 `Theme/MangoTheme.swift` 的 Block 段。
enum BlockAppearance {

    struct Palette {
        var background: Color
        var border: Color
        var accent: Color
        var foreground: Color
    }

    /// 色值全部取 `MangoTheme.Block` 的动态色对（浅 / 深随外观自动切换，P6 §3.2）。
    /// `dark` 参数保留只为兼容既有调用点；实际明暗由动态色跟随 `NSApp` 外观。
    static func palette(_ tint: BlockTint, dark: Bool) -> Palette {
        switch tint {
        case .plain:
            // 不跟 controlBackgroundColor 走：深色下它和画布同色，块会"消失"。
            // 显式给一档比画布略亮/略深的表面色，块边界才立得住。
            return Palette(background: MangoTheme.Block.plainSurface,
                           border: MangoTheme.Block.plainBorder,
                           accent: MangoTheme.Block.plainAccent,
                           foreground: MangoTheme.textPrimary)
        case .sand:
            return Palette(background: MangoTheme.Block.sandSurface,
                           border: MangoTheme.Block.sandBorder,
                           accent: MangoTheme.Block.sandAccent,
                           foreground: MangoTheme.textPrimary)
        case .sage:
            return Palette(background: MangoTheme.Block.sageSurface,
                           border: MangoTheme.Block.sageBorder,
                           accent: MangoTheme.Block.sageAccent,
                           foreground: MangoTheme.textPrimary)
        case .rose:
            return Palette(background: MangoTheme.Block.roseSurface,
                           border: MangoTheme.Block.roseBorder,
                           accent: MangoTheme.Block.roseAccent,
                           foreground: MangoTheme.textPrimary)
        case .sky:
            return Palette(background: MangoTheme.Block.skySurface,
                           border: MangoTheme.Block.skyBorder,
                           accent: MangoTheme.Block.skyAccent,
                           foreground: MangoTheme.textPrimary)
        case .violet:
            return Palette(background: MangoTheme.Block.violetSurface,
                           border: MangoTheme.Block.violetBorder,
                           accent: MangoTheme.Block.violetAccent,
                           foreground: MangoTheme.textPrimary)
        case .graphite:
            // 深浅两态都保持深底浅字：代码块/引用块在纸白画布上要能跳出来
            return Palette(background: MangoTheme.Block.codeSurface,
                           border: MangoTheme.Block.codeBorder,
                           accent: MangoTheme.Block.codeAccent,
                           foreground: MangoTheme.Block.codeText)
        }
    }

    static func cornerRadius(_ shape: BlockShape) -> CGFloat {
        switch shape {
        case .card: return 8
        case .note: return 6
        case .quote: return 6
        case .pill: return 22
        case .code: return 8
        }
    }

    static func tint(_ style: BlockStyle, dark: Bool) -> Palette {
        // 代码形状强制深底等宽：那是它的语义，不该被底色选成浅色破坏
        style.shape == .code ? palette(.graphite, dark: dark) : palette(style.tint, dark: dark)
    }

    /// 正文档位：字号档与画布 zoom 相乘，两者独立（§7.8）。
    static func baseSize(_ scale: FontScale, zoom: CGFloat) -> CGFloat {
        12 * scale.multiplier * zoom
    }

    /// 折叠阈值：12 行。行高按"字号 × 1.85"估（1.45 行距 + 段间距 0.4），
    /// 不然列表/多段文的分段间距会被漏算，实际只有 8 行就折了。
    static func foldHeight(size: CGFloat) -> CGFloat {
        12 * size * 1.85 + 20
    }

    static func isItalic(_ shape: BlockShape) -> Bool { shape == .quote }
    static func isMonospaced(_ shape: BlockShape) -> Bool { shape == .code }

}

/// 形状 + 底色。抽成一个视图是为了让"便签的色条""引述的竖线"只写一次，
/// 且**不给块本体加旋转**：视觉倾斜会让选框/手柄和实际命中区错位，手感比好看重要。
struct BlockBackground: View {
    let style: BlockStyle
    var selected = false
    /// 悬停时描边提亮到 `accent` 40%（P6 §3.5 B），不改变块尺寸
    var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = BlockAppearance.tint(style, dark: scheme == .dark)
        let radius = BlockAppearance.cornerRadius(style.shape)

        ZStack {
            base(palette: palette, radius: radius)

            switch style.shape {
            case .note:
                // 便签：左侧色条 + 右上折角
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.accent)
                    .frame(width: 3)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                FoldCorner()
                    .fill(palette.border)
                    .frame(width: 12, height: 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .clipShape(RoundedRectangle(cornerRadius: radius))
            case .quote:
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(palette.accent)
                    .frame(width: 3)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .card, .pill, .code:
                EmptyView()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    selected ? MangoTheme.accent
                        : (hovering ? MangoTheme.accent.opacity(0.40) : palette.border),
                    lineWidth: selected ? 2 : MangoTheme.Metric.hairline
                )
        )
        // 选中淡晕（P6 §3.2）：2px accent 外环 + accentSoft 柔光，不改变块尺寸
        .shadow(color: selected ? MangoTheme.accent.opacity(0.28) : .clear, radius: selected ? 4 : 0)
    }

    @ViewBuilder
    private func base(palette: BlockAppearance.Palette, radius: CGFloat) -> some View {
        if style.shape == .pill {
            Capsule(style: .continuous)
                .fill(palette.background)
                .overlay(Capsule(style: .continuous).fill(palette.accent.opacity(0.14)))
        } else {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(palette.background)
        }
    }
}

private struct FoldCorner: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
