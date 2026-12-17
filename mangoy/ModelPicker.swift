import SwiftUI
import MangoYCore

/// 模型 / 思考强度选择器（对齐 MangoX `ModelPicker`）：
/// 一根药丸 → popover（上半模型列表 + 下半思考强度渐变滑轨）。
///
/// 受控：只吃绑定 `model` / `thinking`，选中即写回（`AgentSession` 的 didSet 负责落 UserDefaults）。
/// 必须用 `.popover` 而非 `Menu`：原生 `Menu` 只渲染「首个 Image + 首个 Text」，装不下自绘滑轨。
struct AgentModelPicker: View {
    @Binding var model: DeepSeekClient.Model
    @Binding var thinking: ThinkingLevel

    @State private var showPanel = false

    private let panelWidth: CGFloat = 320
    private let listMaxHeight: CGFloat = 240
    /// 滑轨几何（对齐 MangoX）：轨 20pt、把手 26pt、刻度 2×8pt 竖线
    private let trackHeight: CGFloat = 20
    private let knobSize: CGFloat = 26
    private let tickWidth: CGFloat = 2
    private let tickHeight: CGFloat = 8

    /// 蓝 → 紫 → 粉：越靠右想得越多
    private let railGradient = LinearGradient(
        colors: [MangoTheme.railStart, MangoTheme.railMid, MangoTheme.railEnd],
        startPoint: .leading, endPoint: .trailing
    )

    var body: some View {
        Button {
            showPanel.toggle()
        } label: {
            pill
        }
        .buttonStyle(.plain)
        // 输入条贴在窗口底部，popover 必须朝上弹（`arrowEdge: .top` 实测落在下方被屏幕底裁掉）
        .popover(isPresented: $showPanel, arrowEdge: .top) {
            panel
        }
        .help("模型与思考强度（选中即生效，下一回合开始）")
    }

    // MARK: - 药丸

    /// 单 Text 拼接（图标基线 / 行高稳定），裸标签形态 —— 坐在输入卡底栏上。
    private var pill: some View {
        (Text(Image(systemName: "bolt.fill"))
            .font(.system(size: 10))
            .foregroundColor(MangoTheme.textMuted)
         + Text(" \(model.displayName)")
            .font(MangoType.uiRegular)
            .foregroundColor(MangoTheme.textTertiary)
         + Text(" \(thinking.displayName)")
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(MangoTheme.textPrimary)
         + Text(Image(systemName: "chevron.down"))
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(MangoTheme.textMuted))
            .frame(height: 24)
            .contentShape(Rectangle())
    }

    // MARK: - 面板

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(DeepSeekClient.Model.allCases, id: \.self) { item in
                    modelRow(item)
                }
            }
            .frame(maxHeight: listMaxHeight, alignment: .top)
            Divider()
            levelSlider
        }
        .padding(.vertical, 5)
        .frame(width: panelWidth)
    }

    private func modelRow(_ item: DeepSeekClient.Model) -> some View {
        let selected = item == model
        return Button {
            // 换模型不关面板 —— 接着拖强度是常态操作
            model = item
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MangoTheme.textPrimary)
                    Text("api.deepseek.com")
                        .font(MangoType.mono(10))
                        .foregroundStyle(MangoTheme.textMuted)
                }
                Spacer(minLength: 12)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MangoTheme.textPrimary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(selected ? MangoTheme.bgSidebar : Color.clear)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 思考强度滑轨

    private var levelSlider: some View {
        let stops = ThinkingLevel.allCases
        let idx = stops.firstIndex(of: thinking) ?? 0
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "brain")
                    .font(.system(size: 10))
                    .foregroundStyle(MangoTheme.textMuted)
                Text(stops[idx].displayName)
                    .font(MangoType.uiRegular)
                    .foregroundStyle(MangoTheme.textPrimary)
                Spacer(minLength: 8)
            }
            track(stops: stops, idx: idx)
                .frame(height: knobSize)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    /// 第 i 个停靠点的横坐标（把手中心）
    private func stopCenter(_ i: Int, travel: CGFloat, gaps: Int) -> CGFloat {
        travel * CGFloat(i) / CGFloat(gaps) + knobSize / 2
    }

    /// 自绘拖拽轨道：两层同款渐变（0.28 床 + 已达成段 mask 裁切）+ 颗粒 + 竖线刻度 + 圆形把手。
    private func track(stops: [ThinkingLevel], idx: Int) -> some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let gaps = max(stops.count - 1, 1)
            let travel = max(w - knobSize, 0)
            let mid = knobSize / 2
            let x = stopCenter(min(max(idx, 0), stops.count - 1), travel: travel, gaps: gaps)
            ZStack(alignment: .leading) {
                Capsule().fill(railGradient)
                    .frame(width: w, height: trackHeight)
                    .opacity(0.28)
                    .position(x: w / 2, y: mid)
                Capsule().fill(railGradient)
                    .frame(width: w, height: trackHeight)
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                    .position(x: w / 2, y: mid)

                RailParticles(width: w, midY: mid)
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }

                // 刻度：destinationOut 挖洞（露面板底色），只许在本组内挖
                ForEach(stops.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.black)
                        .frame(width: tickWidth, height: tickHeight)
                        .blendMode(.destinationOut)
                        .position(x: stopCenter(i, travel: travel, gaps: gaps), y: mid)
                }
                Circle().fill(MangoTheme.bgBase)
                    .frame(width: knobSize, height: knobSize)
                    .overlay(Circle().stroke(MangoTheme.border.opacity(0.7), lineWidth: 0.5))
                    .position(x: x, y: mid)
            }
            .frame(height: knobSize)
            .compositingGroup()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { v in
                    let raw = v.location.x - mid
                    let ratio = travel <= 0 ? 0 : min(max(raw, 0), travel) / travel
                    let slot = Int((ratio * CGFloat(gaps)).rounded())
                    let landed = min(max(slot, 0), stops.count - 1)
                    guard stops[landed] != thinking else { return }
                    thinking = stops[landed]
                }
            )
        }
    }
}

/// 滑轨颗粒层：确定性种子 + 包络动效（移植自 MangoX `RailParticles`）。
private struct RailParticles: View {
    let width: CGFloat
    let midY: CGFloat
    var seed: UInt64 = 0x5EED_1CE

    private let count = 22
    private let sizes: [CGFloat] = [2, 3, 4, 6]
    private let margin: CGFloat = 10
    private let spreadY: CGFloat = 11

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(items) { item in
                Grain(item: item)
            }
        }
        .allowsHitTesting(false)
    }

    private var items: [GrainItem] {
        var rng = LCG(seed: seed)
        let inner = max(width - margin * 2, 1)
        return (0..<count).map { i in
            let ux = rng.next(), uy = rng.next(), us = rng.next(), uo = rng.next()
            return GrainItem(
                index: i,
                size: sizes[Int(us * Double(sizes.count)) % sizes.count],
                x: margin + CGFloat(ux) * inner,
                y: midY + (CGFloat(uy) - 0.5) * spreadY,
                opacity: 0.22 + uo * 0.62,
                duration: 2.6 + ux * 2.4,
                delay: uy * 1.4,
                driftX: 1.5 + uo * 2.0,
                driftY: 0.8 + us * 1.2
            )
        }
    }
}

private struct GrainItem: Identifiable {
    let index: Int
    let size: CGFloat
    let x: CGFloat
    let y: CGFloat
    let opacity: Double
    let duration: Double
    let delay: Double
    let driftX: CGFloat
    let driftY: CGFloat
    var id: Int { index }
    var isSquare: Bool { size >= 4 }
}

private struct Grain: View {
    let item: GrainItem
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var away = false

    var body: some View {
        Group {
            if item.isSquare {
                Rectangle().fill(Color.white.opacity(item.opacity))
                    .frame(width: item.size, height: item.size)
            } else {
                Circle().fill(Color.white.opacity(item.opacity))
                    .frame(width: item.size, height: item.size)
            }
        }
        .position(x: item.x, y: item.y)
        .offset(x: away ? item.driftX : -item.driftX,
                y: away ? item.driftY : -item.driftY)
        .opacity(away ? 1 : 0.55)
        .animation(reduceMotion ? nil : .easeInOut(duration: item.duration)
            .repeatForever(autoreverses: true)
            .delay(item.delay), value: away)
        .onAppear {
            if !reduceMotion { away = true }
        }
    }
}

private struct LCG {
    private var s: UInt64
    init(seed: UInt64) { s = seed }
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double((s >> 33) % 100_000) / 100_000.0
    }
}
