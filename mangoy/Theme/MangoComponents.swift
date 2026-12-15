import SwiftUI

/// P6.1a：全 App 共用的卡片（设置窗先用，P6.1b 起其他面复用）。
/// 面 = `surface`、1px `border`、圆角 12、不用重阴影——白卡靠与纸底的灰阶差立住。
struct MangoCard<Content: View>: View {
    var padding: CGFloat = MangoTheme.Metric.cardPadding
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MangoTheme.Metric.cardRadius, style: .continuous)
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(MangoTheme.surface))
            .overlay(shape.strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
    }
}

/// 1px 主题分隔线（不用系统 `Divider()` 的默认亮线）。
struct MangoDivider: View {
    var body: some View {
        Rectangle()
            .fill(MangoTheme.divider)
            .frame(maxWidth: .infinity)
            .frame(height: MangoTheme.Metric.hairline)
    }
}

struct SettingsCardHeader: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(MangoType.section)
                .foregroundStyle(MangoTheme.textPrimary)
            if let detail {
                Text(detail)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    /// 闭包而不是现成视图 —— `@ViewBuilder` 只能挂在闭包属性上（写成 `var control: Control`
    /// 时 memberwise init 收发成视图，调用点的尾闭包语法直接编不过）。
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: MangoTheme.Spacing.space4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(MangoType.section)
                    .foregroundStyle(MangoTheme.textPrimary)
                Text(detail)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
    }
}

extension View {
    /// 用法与旧版一字不差，调用点不用改。
    func settingsRow<Control: View>(title: LocalizedStringKey,
                                    detail: LocalizedStringKey,
                                    @ViewBuilder control: @escaping () -> Control) -> some View {
        SettingsRow(title: title, detail: detail, control: control)
    }

    /// 主题卡片：padding 16 / 圆角 12 / 1px `border` / `surface` 底。
    func mangoCard(padding: CGFloat = MangoTheme.Metric.cardPadding) -> some View {
        MangoCard(padding: padding) { self }
    }

    /// 设置页卡片（兼容旧调用点）。
    func settingsCard() -> some View {
        mangoCard(padding: MangoTheme.Metric.cardPadding)
    }
}

/// P6.3 §5.2：统一空态组件。`symbol` 线性 SF Symbol + 标题 + 最多两行说明 +
/// 一个主按钮（可选）+ 次级动作 / 小提示；不铺插画，居中偏上，不压住主导航。
struct EmptyStateView: View {
    let symbol: String
    let title: String
    let detail: String
    var primaryTitle: String? = nil
    var primaryAction: (() -> Void)? = nil
    var primaryDisabled: Bool = false
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    var hint: String? = nil
    var compact: Bool = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: compact ? 20 : 30, weight: .regular))
                .foregroundStyle(MangoTheme.accent.opacity(compact ? 0.45 : 0.55))
            Text(title)
                .font(compact ? MangoType.section : MangoType.title)
                .foregroundStyle(MangoTheme.textPrimary)
                .multilineTextAlignment(.center)
            if !detail.isEmpty {
                Text(detail)
                    .font(MangoType.uiRegular)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let primaryTitle, let primaryAction {
                Button(primaryTitle, action: primaryAction)
                    .buttonStyle(.plain)
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.onAccent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.md, style: .continuous)
                        .fill(MangoTheme.accentAction))
                    .opacity(primaryDisabled ? 0.5 : 1)
                    .disabled(primaryDisabled)
                    .padding(.top, 4)
            }
            if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .buttonStyle(.plain)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.accentAction)
            }
            if let hint {
                Text(hint)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, compact ? 10 : 16)
        .frame(maxWidth: compact ? 300 : 380)
    }
}
