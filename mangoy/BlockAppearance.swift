import SwiftUI
import MangoYCore

/// 块外观的颜色与几何（P1 §7.8 第 2 条）。
///
/// **全部走语义色对**（浅/深各一套），不写死单一 hex：深色模式下"白底黑字"最刺眼，
/// 那是 P1.7 走查里必踩的一条。颜色值集中在这一个文件，改配色不用翻视图。
enum BlockAppearance {

    struct Palette {
        var background: Color
        var border: Color
        var accent: Color
        var foreground: Color
    }

    static func palette(_ tint: BlockTint, dark: Bool) -> Palette {
        switch tint {
        case .plain:
            // 不跟 controlBackgroundColor 走：深色下它和画布同色，块会"消失"。
            // 显式给一档比画布略亮/略深的表面色，块边界才立得住。
            return dark
                ? Palette(background: hex(0x2A2C30), border: hex(0x3B3E44), accent: hex(0x9AA0A8), foreground: .primary)
                : Palette(background: hex(0xFFFFFF), border: hex(0xE5E5EA), accent: hex(0x8A8F98), foreground: .primary)
        case .sand:
            return dark
                ? Palette(background: hex(0x3A3427), border: hex(0x4E4633), accent: hex(0xD8B36A), foreground: .primary)
                : Palette(background: hex(0xF8F2E4), border: hex(0xE7DAC0), accent: hex(0xB98A3E), foreground: .primary)
        case .sage:
            return dark
                ? Palette(background: hex(0x29332A), border: hex(0x3B483B), accent: hex(0x8FBF88), foreground: .primary)
                : Palette(background: hex(0xEDF3E9), border: hex(0xD3E0CB), accent: hex(0x5F8C5A), foreground: .primary)
        case .rose:
            return dark
                ? Palette(background: hex(0x3A2A2F), border: hex(0x4E3940), accent: hex(0xE09AAE), foreground: .primary)
                : Palette(background: hex(0xFBEEF1), border: hex(0xEFD4DB), accent: hex(0xC4697F), foreground: .primary)
        case .sky:
            return dark
                ? Palette(background: hex(0x22303C), border: hex(0x32485A), accent: hex(0x7FB3E0), foreground: .primary)
                : Palette(background: hex(0xEAF2FA), border: hex(0xCCDDEF), accent: hex(0x4A7FB5), foreground: .primary)
        case .violet:
            return dark
                ? Palette(background: hex(0x2F293D), border: hex(0x443C58), accent: hex(0xB2A0E8), foreground: .primary)
                : Palette(background: hex(0xF1EDFB), border: hex(0xDCCFF2), accent: hex(0x7B62B8), foreground: .primary)
        case .graphite:
            // 深浅两态都保持深底浅字：代码块/引用块在纸白画布上要能跳出来
            return Palette(
                background: dark ? hex(0x16181B) : hex(0x22252A),
                // 深色下画布本身也深：边框要比底色亮一档，否则代码块看不出是张卡
                border: dark ? hex(0x3E434B) : hex(0x34383F),
                accent: hex(0x9AA0A8),
                foreground: hex(0xEDEFF2)
            )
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

    private static func hex(_ value: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// 形状 + 底色。抽成一个视图是为了让"便签的色条""引述的竖线"只写一次，
/// 且**不给块本体加旋转**：视觉倾斜会让选框/手柄和实际命中区错位，手感比好看重要。
struct BlockBackground: View {
    let style: BlockStyle
    var selected = false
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
                    selected ? Color.accentColor : palette.border,
                    lineWidth: selected ? 1.5 : 0.5
                )
        )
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
