import SwiftUI
import ResoundCore

// 会议页各部分共用的小件：转录行、进度条、窗口拖动区、Markdown 渲染入口、查找高亮、日期格式。

/// 放在自绘标题栏背后：让这块区域能拖动窗口。配合 `window.isMovableByWindowBackground = false`，
/// 实现「只有标题栏能拖窗、其余内容区不动窗」。
struct TitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

// MARK: - 摘要 Markdown 渲染（MarkdownUI，GitHub 风：嵌套列表/表格/代码块齐全）

// Markdown 渲染的统一入口。内部走原生 MarkdownNative（swift-markdown 解析 + 自绘 + LazyVStack 虚拟化）。
// Equatable 仍保留：外层视图重算时（切标签、识别进度…）
// 文本/主题不变即剪枝、不重建子树。只比 pal.isDark + text/highlight。
struct SummaryMarkdown: View, Equatable {
    let text: String
    let pal: Palette
    var highlight: String = ""   // 保留签名兼容；行内查找高亮交给转录页，摘要走完整 Markdown

    init(text: String, pal: Palette, highlight: String = "") {
        self.text = text; self.pal = pal; self.highlight = highlight
    }

    static func == (a: SummaryMarkdown, b: SummaryMarkdown) -> Bool {
        a.text == b.text && a.highlight == b.highlight && a.pal.isDark == b.pal.isDark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MarkdownNative(text: text, pal: pal)   // 原生渲染（swift-markdown 解析 + 自绘），取代 MarkdownUI
            MarkdownCopyBar(markdown: text, pal: pal)   // 底部两档复制：带样式文本 / 原始 Markdown
        }
    }
}

// 富文本底部复制条：SwiftUI 的 textSelection 无法跨块选择，故给两个显式复制入口。
// 「复制文本」写 RTF（粘到 Notion/Word 保留样式），「复制 Markdown」写原始源码。
private struct MarkdownCopyBar: View {
    let markdown: String
    let pal: Palette
    @State private var copied: Kind? = nil
    private enum Kind { case styled, md }

    var body: some View {
        HStack(spacing: 2) {
            Spacer(minLength: 0)
            button(.styled, icon: "doc.richtext", tip: "复制带样式的文本（粘到 Notion/Word 保留格式）")
            button(.md, icon: "chevron.left.forwardslash.chevron.right", tip: "复制原始 Markdown 源码")
        }
    }

    private func button(_ kind: Kind, icon: String, tip: String) -> some View {
        let done = copied == kind
        return Button {
            switch kind {
            case .styled: RichCopy.styled(markdown)
            case .md:     RichCopy.plain(markdown)
            }
            copied = kind
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); if copied == kind { copied = nil } }
        } label: {
            Image(systemName: done ? "checkmark" : icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(done ? pal.ok : pal.text3)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit).hoverCursor().help(tip)
    }
}

/// 把 query 命中的片段加黄色高亮背景（查找时用）。
func highlightMatches(in input: AttributedString, query: String, pal: Palette) -> AttributedString {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return input }
    var attr = input
    let plain = String(input.characters)
    var search = plain.startIndex..<plain.endIndex
    while let r = plain.range(of: q, options: .caseInsensitive, range: search) {
        if let lo = AttributedString.Index(r.lowerBound, within: attr),
           let hi = AttributedString.Index(r.upperBound, within: attr) {
            attr[lo..<hi].backgroundColor = pal.warn.opacity(0.45)
            attr[lo..<hi].foregroundColor = pal.text
        }
        search = r.upperBound..<plain.endIndex
    }
    return attr
}

/// 高亮 query 命中的纯文本 → Text（转录行用）。
func highlightedText(_ s: String, query: String, pal: Palette) -> Text {
    Text(highlightMatches(in: AttributedString(s), query: query, pal: pal))
}

/// 高亮搜索词拆出的每个关键词（与内容搜索同一套拆词和匹配规则）。
func highlightedTerms(_ s: String, query: String, pal: Palette) -> Text {
    var attr = AttributedString(s)
    for r in KeywordQuery.matchRanges(in: s, terms: KeywordQuery(query).words) {
        guard let lo = AttributedString.Index(r.lowerBound, within: attr),
              let hi = AttributedString.Index(r.upperBound, within: attr) else { continue }
        attr[lo..<hi].backgroundColor = pal.warn.opacity(0.45)
        attr[lo..<hi].foregroundColor = pal.text
    }
    return Text(attr)
}

// MARK: - 日期格式
// DateFormatter / ISO8601DateFormatter 创建昂贵（建 ICU/CFLocale）。提为文件级单例复用：
// 列表行每次 hover/选中/识别状态变更都会重算可见行 body，原来每行现建 3 个 formatter（首屏 3N 个）。
// 全在主线程渲染调用；全局 let 懒初始化且线程安全。
private let isoFmt: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()
private let isoFmtFrac: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
private let shortDateFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy年M月d日"; f.locale = Locale(identifier: "zh_CN"); return f }()
private let fullDateFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy年M月d日 · HH:mm"; f.locale = Locale(identifier: "zh_CN"); return f }()

private func isoDate(_ iso: String) -> Date? {
    isoFmt.date(from: iso) ?? isoFmtFrac.date(from: iso)
}
func shortDate(_ iso: String) -> String {
    guard let d = isoDate(iso) else { return String(iso.prefix(10)) }
    return shortDateFmt.string(from: d)
}
func fullDate(_ iso: String) -> String {
    guard let d = isoDate(iso) else { return String(iso.prefix(10)) }
    return fullDateFmt.string(from: d)
}
