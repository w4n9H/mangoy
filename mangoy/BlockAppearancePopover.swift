import SwiftUI
import MangoYCore

/// 单块外观（形状 / 底色 / 字号 / 对齐）：原来是右栏「检查器」的一段，
/// 右栏改成纯 Agent 轨迹后收进块上的 ⋯ 菜单弹层（P2a UI 改版）。
struct BlockAppearancePopover: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.colorScheme) private var colorScheme
    let block: Block

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("外观")
                .font(MangoType.metaMedium)
                .foregroundStyle(MangoTheme.textTertiary)

            HStack(spacing: 4) {
                ForEach(BlockShape.allCases, id: \.self) { shape in
                    shapeButton(shape, selected: block.style.shape == shape) {
                        update { $0.shape = shape }
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 5) {
                ForEach(BlockTint.allCases, id: \.self) { tint in
                    tintSwatch(tint, selected: block.style.tint == tint) {
                        update { $0.tint = tint }
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Picker("", selection: Binding(
                    get: { block.style.fontScale },
                    set: { value in update { $0.fontScale = value } }
                )) {
                    Text("小").tag(FontScale.small)
                    Text("中").tag(FontScale.medium)
                    Text("大").tag(FontScale.large)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 120)

                HStack(spacing: 2) {
                    ForEach(BlockAlign.allCases, id: \.self) { align in
                        alignButton(align, selected: block.style.align == align) {
                            update { $0.align = align }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(width: 236)
    }

    private func update(_ mutate: (inout BlockStyle) -> Void) {
        var style = block.style
        mutate(&style)
        model.setStyle(style, for: block.id)
    }

    private func shapeButton(_ shape: BlockShape, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: shapeSymbol(shape))
                .font(MangoType.ui)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: MangoTheme.Radius.sm)
                        .fill(selected ? MangoTheme.accentSoft : MangoTheme.inputWell)
                )
                .foregroundStyle(selected ? AnyShapeStyle(MangoTheme.accentAction) : AnyShapeStyle(MangoTheme.textSecondary))
        }
        .buttonStyle(.plain)
        .help(shapeName(shape))
    }

    private func tintSwatch(_ tint: BlockTint, selected: Bool, action: @escaping () -> Void) -> some View {
        let palette = BlockAppearance.palette(tint, dark: colorScheme == .dark)
        return Button(action: action) {
            Circle()
                .fill(palette.background)
                .overlay(Circle().strokeBorder(palette.border, lineWidth: 1))
                .overlay(Circle().fill(palette.accent).frame(width: 5, height: 5))
                .frame(width: 17, height: 17)
                .overlay(
                    Circle().strokeBorder(
                        selected ? MangoTheme.accent : Color.clear,
                        lineWidth: 2
                    ).padding(-3)
                )
        }
        .buttonStyle(.plain)
        .help(tintName(tint))
    }

    private func alignButton(_ align: BlockAlign, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: alignSymbol(align))
                .font(MangoType.meta)
                .frame(width: 22, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: MangoTheme.Radius.sm)
                        .fill(selected ? MangoTheme.accentSoft : Color.clear)
                )
                .foregroundStyle(selected ? AnyShapeStyle(MangoTheme.accentAction) : AnyShapeStyle(MangoTheme.textSecondary))
        }
        .buttonStyle(.plain)
        .help(alignName(align))
    }

    private func shapeSymbol(_ shape: BlockShape) -> String {
        switch shape {
        case .card: return "rectangle"
        case .note: return "note.text"
        case .quote: return "text.quote"
        case .pill: return "capsule"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }

    private func shapeName(_ shape: BlockShape) -> String {
        switch shape {
        case .card: return "卡片"
        case .note: return "便签"
        case .quote: return "引述"
        case .pill: return "胶囊"
        case .code: return "代码"
        }
    }

    private func tintName(_ tint: BlockTint) -> String {
        switch tint {
        case .plain: return "跟随系统"
        case .sand: return "沙"
        case .sage: return "苔"
        case .rose: return "玫瑰"
        case .sky: return "天"
        case .violet: return "紫"
        case .graphite: return "石墨"
        }
    }

    private func alignName(_ align: BlockAlign) -> String {
        switch align {
        case .leading: return "左对齐"
        case .center: return "居中"
        case .trailing: return "右对齐"
        }
    }

    private func alignSymbol(_ align: BlockAlign) -> String {
        switch align {
        case .leading: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .trailing: return "text.alignright"
        }
    }
}
