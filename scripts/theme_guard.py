#!/usr/bin/env python3
"""P6 §7.1 视觉静态守卫：硬编码残留 / 字号下限 / 主题 token 对比度。

用法: python3 scripts/theme_guard.py
退出码 0 = 全过；1 = 有违规（逐条打印）。

为什么单独一个脚本而不是塞进 gate.sh：门禁只跑 Core 单测 + App 构建；
主题守卫是纯静态检查，改了视图 / token 时手动跑一遍即可，失败不阻塞编译。
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "mangoy"
THEME = APP / "Theme"
THEME_SWIFT = THEME / "MangoTheme.swift"

ALLOWED_SIZES = {10, 11, 12, 13, 14, 15, 22}
# 设计白名单：画布块正文按 zoom 计算字号，唯一可以出现非常规字号的文件
FONT_WHITELIST = {"BlockCardView.swift"}

FORBIDDEN = [
    (re.compile(r"Color\(hex"), "Color(hex"),
    (re.compile(r"NSColor\(hex"), "NSColor(hex"),
    (re.compile(r"Color\(nsColor:"), "Color(nsColor:"),
    (re.compile(r"Color\.accentColor"), "Color.accentColor"),
    (re.compile(r"\.(regular|ultraThin|thick|thin)Material\b"), "手写 Material"),
]
# 允许的例外：AttributedString 用 NSColor(token) 取动态色
NSCOLOR_TOKEN_OK = re.compile(r"NSColor\(MangoTheme\.")

failures = []
notes = []


def fail(msg):
    failures.append(msg)


# ── 1. 硬编码颜色 / 材质 ────────────────────────────────────────────
for path in sorted(APP.rglob("*.swift")):
    if THEME in path.parents:
        continue
    for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        for pattern, label in FORBIDDEN:
            if pattern.search(line):
                fail(f"{path.relative_to(ROOT)}:{lineno}: 禁止 {label}")


# ── 2. 字号下限 ────────────────────────────────────────────────────
size_re = re.compile(r"\.font\(\.system\(size:\s*([0-9]+(?:\.[0-9]+)?)")
for path in sorted(APP.rglob("*.swift")):
    if THEME in path.parents:
        continue
    for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        m = size_re.search(line)
        if not m:
            continue
        raw = m.group(1)
        size = float(raw)
        if path.name in FONT_WHITELIST and "zoom" in line:
            notes.append(f"白名单(zoom): {path.relative_to(ROOT)}:{lineno}: {raw}pt")
            continue
        # 允许 `size: size * ...` 这类变量表达式，上面的 regex 不会命中
        if size not in ALLOWED_SIZES:
            fail(f"{path.relative_to(ROOT)}:{lineno}: 字号 {raw} 不在 {sorted(ALLOWED_SIZES)} 内")


# ── 3. 主题 token 对比度 ───────────────────────────────────────────
def luminance(hexval):
    r, g, b = (hexval >> 16) & 255, (hexval >> 8) & 255, hexval & 255

    def f(c):
        c /= 255.0
        return c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4

    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)


def contrast(a, b):
    la, lb = luminance(a), luminance(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)


def mix(fg, bg, alpha):
    f = [(fg >> 16) & 255, (fg >> 8) & 255, fg & 255]
    b = [(bg >> 16) & 255, (bg >> 8) & 255, bg & 255]
    t = [round(fc * alpha + bc * (1 - alpha)) for fc, bc in zip(f, b)]
    return (t[0] << 16) | (t[1] << 8) | t[2]


source = THEME_SWIFT.read_text(encoding="utf-8")
pair_re = re.compile(
    r"static let (\w+) = adaptive\(light: 0x([0-9A-Fa-f]{6}), dark: 0x([0-9A-Fa-f]{6})\)"
)
light, dark = {}, {}
for name, l, d in pair_re.findall(source):
    light[name] = int(l, 16)
    dark[name] = int(d, 16)

REQUIRED_SURFACES = [
    "bgBase", "bgSidebar", "canvasPaper", "surface",
    "surfaceRaised", "inputWell", "accentSoft", "userBubble",
]
TEXT_BODY = ["textPrimary", "textSecondary", "textTertiary"]
NON_TEXT = ["textMuted", "accent"]
SEMANTIC = ["success", "warning", "danger"]

for theme_name, tokens in (("light", light), ("dark", dark)):
    missing = [
        name for name in REQUIRED_SURFACES + TEXT_BODY + NON_TEXT + SEMANTIC
        + ["accentAction", "onAccent", "codeSurface", "codeText"]
        if name not in tokens
    ]
    if missing:
        fail(f"{theme_name}: MangoTheme 缺少 token {missing}")
        continue

    for fg in TEXT_BODY:
        for bg in REQUIRED_SURFACES:
            r = contrast(tokens[fg], tokens[bg])
            if r < 4.5:
                fail(f"{theme_name}: {fg} on {bg} = {r:.2f} < 4.5")

    for fg in NON_TEXT:
        for bg in REQUIRED_SURFACES:
            r = contrast(tokens[fg], tokens[bg])
            if r < 3.0:
                fail(f"{theme_name}: {fg} on {bg} = {r:.2f} < 3.0")

    # accentAction 既做主按钮底（配 onAccent）也做小号链接文字
    for bg in REQUIRED_SURFACES:
        r = contrast(tokens["accentAction"], tokens[bg])
        if r < 4.5:
            fail(f"{theme_name}: accentAction 文字 on {bg} = {r:.2f} < 4.5")
    r = contrast(tokens["onAccent"], tokens["accentAction"])
    if r < 4.5:
        fail(f"{theme_name}: onAccent on accentAction = {r:.2f} < 4.5")

    for sem in SEMANTIC:
        r = contrast(tokens[sem], tokens["surface"])
        if r < 4.5:
            fail(f"{theme_name}: {sem} on surface = {r:.2f} < 4.5")
        soft = mix(tokens[sem], tokens["surface"], 0.12)
        r2 = contrast(tokens[sem], soft)
        if r2 < 4.0:
            fail(f"{theme_name}: {sem} on soft(12%) = {r2:.2f} < 4.0")

    r = contrast(tokens["codeText"], tokens["codeSurface"])
    if r < 4.5:
        fail(f"{theme_name}: codeText on codeSurface = {r:.2f} < 4.5")

    # 块 tint：装饰色条对块面 ≥3:1
    for name, val in tokens.items():
        if name.endswith("Accent") and name[:-6] + "Surface" in tokens:
            surface_name = name[:-6] + "Surface"
            r = contrast(val, tokens[surface_name])
            if r < 3.0:
                fail(f"{theme_name}: {name} on {surface_name} = {r:.2f} < 3.0")


def main():
    if failures:
        print(f"THEME GUARD FAIL · {len(failures)} 项")
        for item in failures:
            print("  - " + item)
        return 1
    print("THEME GUARD PASS")
    print(f"  - 硬编码颜色 / 材质 / 系统强调色：0 处")
    print(f"  - 字号白名单（zoom）：{len(notes)} 处")
    print(f"  - token 对比度：浅 / 深各 {len(light)} 个 token 的配对全部达标")
    return 0


if __name__ == "__main__":
    sys.exit(main())
