import SwiftUI
import AppKit

// MARK: - Liquid Glass
//
// 玻璃只用在控件层（侧栏、工具栏、播放条、浮窗、弹窗），正文始终不透明：好读，也不用每帧模糊整页内容。
// macOS 26 以上用系统的 glassEffect（会自动照顾「降低透明度」等辅助功能设置），更旧的系统退回半透明材质。

extension Palette {
    /// Tint for glass that floats over other apps' windows: whatever is behind (black or white), the text
    /// on it has to stay readable. Untinted glass over a dark window left dark text on dark grey.
    var panelTint: Color { bg.opacity(isDark ? 0.7 : 0.78) }
}

extension View {
    /// 玻璃底。`tint` 是铺在玻璃上面的一层底色，用在下面内容不可控、上面要读文字的地方（浮窗、弹窗）。
    /// 不用 `Glass.tint`：它不会变得更不透明，浅色主题的浮窗压在深色窗口上时文字看不清（2026-12-25 截图验证）。
    @ViewBuilder func glass<S: InsettableShape>(_ pal: Palette, in shape: S, interactive: Bool = false,
                                                tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            background { if let tint { shape.fill(tint) } }
                .glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            materialGlass(pal, in: shape, tint: tint)
        }
        #else
        materialGlass(pal, in: shape, tint: tint)
        #endif
    }

    /// 浮在正文上面的玻璃控件（分段切换、工具组、查找条、播放条）：玻璃 + 底色 + 细边。
    func controlGlass<S: InsettableShape>(_ pal: Palette, in shape: S) -> some View {
        glass(pal, in: shape, tint: pal.control)
            .overlay(shape.strokeBorder(pal.border, lineWidth: 1).allowsHitTesting(false))
    }

    private func materialGlass<S: InsettableShape>(_ pal: Palette, in shape: S, tint: Color?) -> some View {
        background { shape.fill(tint ?? .clear) }
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(pal.borderStrong, lineWidth: 1))
    }
}

/// 窗口后面的桌面透上来的底（侧栏下面用）。
struct WindowBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// 工具栏里的一个图标按钮（放进 `GlassToolGroup`）。
struct ToolIcon: View {
    let pal: Palette
    let icon: String
    var on = false
    var body: some View {
        Image(systemName: icon).font(.system(size: 14, weight: .medium))
            .foregroundStyle(on ? pal.accentText : pal.text)
            .frame(width: 34, height: 32)
            .background(on ? pal.accentSoft : .clear, in: Capsule(style: .continuous))
            .contentShape(Rectangle())
    }
}

/// 一组工具按钮共用一块玻璃。
struct GlassToolGroup<Content: View>: View {
    let pal: Palette
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 0) { content }
            .padding(3)
            .controlGlass(pal, in: Capsule(style: .continuous))
    }
}

/// 分段切换（摘要 / 转录）。选中的样子和侧栏选中行一致：橙色浅底 + 橙色字，深浅主题都分得清。
struct GlassSegments<T: Hashable>: View {
    let pal: Palette
    let items: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0) { value, label in
                let on = selection == value
                Button { selection = value } label: {
                    Text(label).font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(on ? pal.accentText : pal.text2)
                        .padding(.horizontal, 20).frame(height: 32)
                        .background(on ? pal.accentSoft : .clear, in: Capsule(style: .continuous))
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .controlGlass(pal, in: Capsule(style: .continuous))
    }
}

/// Single-line field with its own placeholder: the system one is too faint on glass, and it keeps the old
/// colour when the app switches between light and dark.
struct PlainField: View {
    let prompt: String
    @Binding var text: String
    var secure = false
    @Environment(\.palette) private var pal
    init(_ prompt: String, text: Binding<String>, secure: Bool = false) { self.prompt = prompt; _text = text; self.secure = secure }
    var body: some View {
        Group { if secure { SecureField("", text: $text) } else { TextField("", text: $text) } }
            .textFieldStyle(.plain)
            .overlay(alignment: .leading) {
                if text.isEmpty { Text(prompt).foregroundStyle(pal.isDark ? pal.text2 : pal.text3).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .accessibilityLabel(prompt)
    }
}

/// 主按钮（白字）。
struct PrimaryPill: View {
    let pal: Palette
    let title: String
    var fill: Color?
    var height: CGFloat = 34
    var body: some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 18).frame(height: height)
            .background(fill ?? pal.accentFill, in: Capsule(style: .continuous))
    }
}

/// 次按钮。
struct SecondaryPill: View {
    let pal: Palette
    let title: String
    var height: CGFloat = 34
    var body: some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(pal.text)
            .padding(.horizontal, 18).frame(height: height)
            .background(pal.fill, in: Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
    }
}

/// 下拉菜单按钮。系统的弹出按钮跟着主题色走，浅色下会变成白字白底，所以自己画。
struct MenuPill<Items: View>: View {
    let pal: Palette
    let title: String
    @ViewBuilder var items: Items
    var body: some View {
        Menu { items } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(pal.text).padding(.horizontal, 16).frame(height: 34)
            .background(pal.fill, in: Capsule(style: .continuous)).contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

/// 有侧栏的窗口外框（主窗口、设置共用）：左边一块浮着的玻璃侧栏，右边不透明的内容。
struct GlassSplit<Side: View, Content: View>: View {
    let pal: Palette
    let sideWidth: CGFloat
    @ViewBuilder var side: Side
    @ViewBuilder var content: Content
    static var inset: CGFloat { 10 }
    var body: some View {
        ZStack(alignment: .topLeading) {
            WindowBackdrop()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(pal.bg)
                .padding(.leading, sideWidth + Self.inset * 2)
            side
                .frame(width: sideWidth)
                .frame(maxHeight: .infinity)
                .glass(pal, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(Self.inset)
        }
    }
}
