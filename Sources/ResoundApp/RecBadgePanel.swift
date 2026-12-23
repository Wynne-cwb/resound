import SwiftUI
import AppKit
import Combine
import ResoundCore

/// 录音浮窗：录音期间在屏幕上常驻的一颗可拖动小药丸——脉冲红点 + 计时 + 停止按钮。
/// 与 MeetingPanel 同构：独立浮动 NSPanel，跨 Space/全屏可见，主窗口最小化/关闭(App 仍在菜单栏后台)也照常显示。
/// 受「设置 › 通用 › 录音浮窗」开关控制；可拖到屏幕任意位置，位置自动记忆。
/// 实时转录（2026-12-22）：「录音时实时转录」开着时药丸变宽（默认 420pt），第二行显示最新的话（一行，头部截断，
/// 正在说的那句颜色更浅）或「实时转录准备中…」/「正在听…」/「实时转录中断」；停止钮旁的箭头展开/收起药丸
/// 下方的转录列表（LiveTranscriptList）；展开时拖左边、下边或左下角改大小（RecBadgeSize，自动记忆）。尺寸变化时保持右上角不动。关掉时药丸与原来完全一样。
@MainActor
final class RecBadgePanelController {
    static let shared = RecBadgePanelController()

    /// 与 SettingsModel 共用此键：SettingsModel 写、这里读，始终取最新值。默认开。
    static let recBadgeKey = "resound.toggle.recbadge"
    /// 开关在录音中被切换时发出，触发浮窗即时显示/隐藏。
    static let toggleChanged = Notification.Name("resound.recBadge.toggleChanged")

    private var panel: NSPanel?
    private var recorder: RecordingController?
    private var app: AppModel?
    private var cancellables = Set<AnyCancellable>()
    private var configured = false
    private var positioned = false
    private let size = RecBadgeSize()
    /// Where a resize began: the mouse (screen coordinates) and the size then.
    private var resizeStart: (mouse: NSPoint, size: CGSize)?
    private static let frameKey = "resound.recBadge.frame.v2"

    /// App 启动后调用一次（idempotent）；订阅活在单例里，不随窗口销毁。
    func configure(recorder: RecordingController, app: AppModel) {
        guard !configured else { return }
        configured = true
        self.recorder = recorder
        self.app = app
        // 录音开始/结束都靠 phase 驱动显隐。
        recorder.$phase.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        // 录音中切换「录音浮窗」开关 → 即时显隐。
        NotificationCenter.default.publisher(for: Self.toggleChanged).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        // 主题切换时若正显示则重建内容（沿用最新调色板）。
        app.$isDark.dropFirst()
            .sink { [weak self] _ in if self?.panel?.isVisible == true { self?.rebuildContent() } }
            .store(in: &cancellables)
        // Live transcript: the second row appears/disappears and the list expands/collapses → refit the panel.
        let live = LiveTranscriptController.shared
        live.$barRow.map { $0 != nil }.removeDuplicates().combineLatest(live.$expanded.removeDuplicates())
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // After SwiftUI has laid out the new content.
                DispatchQueue.main.async { self?.fitToContent() }
            }.store(in: &cancellables)
        // Display plugged/unplugged/rearranged: pull the badge back if it ended up off-screen.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.ensureOnScreen() }.store(in: &cancellables)
    }

    private var badgeEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.recBadgeKey) as? Bool ?? true
    }

    /// 录音中且开关开 → 显示；否则隐藏。
    private func refresh() {
        guard let recorder else { return }
        if recorder.isRecording && badgeEnabled { show() } else { hide() }
    }

    private func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        rebuildContent()                 // 先定好最终尺寸（setContentSize 会移动原点）
        if !positioned {                 // 首次：恢复上次记忆位置，否则落底部居中
            positioned = true
            if !panel.setFrameUsingName(Self.frameKey) { placeDefault(panel) }
            panel.setFrameAutosaveName(Self.frameKey)   // 之后拖动自动记忆
        }
        limitSizeToScreen()
        fitToContent()                   // 记忆的 frame 带着旧尺寸（实时转录开/关、列表展开与否不同）
        ensureOnScreen()
        panel.orderFrontRegardless()
    }

    private func hide() { panel?.orderOut(nil) }

    /// The remembered frame may belong to a display that is no longer connected; re-place it if so.
    private func ensureOnScreen() {
        limitSizeToScreen()
        fitToContent()
        guard let panel, !FloatingPanelPlacement.isOnScreen(panel.frame) else { return }
        placeDefault(panel)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 80),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        // SwiftUI swallows mouseDown, so background dragging never reaches AppKit; RecBadgeCard drags via onDrag.
        p.isMovableByWindowBackground = false
        p.hidesOnDeactivate = false
        return p
    }

    private func rebuildContent() {
        guard let panel, let recorder, let app else { return }
        let card = RecBadgeCard(rec: recorder, live: LiveTranscriptController.shared, pal: .make(dark: app.isDark),
                                onStop: { [weak recorder] in recorder?.stopAndIngest() },
                                onDrag: { [weak self] in self?.drag($0) },
                                onDragEnd: { [weak self] in self?.panel?.saveFrame(usingName: Self.frameKey) },
                                size: size,
                                onResize: { [weak self] in self?.resize($0) },
                                onResizeEnd: { [weak self] in self?.endResize() })
            .fixedSize()
            .padding(14)   // 透明留白：给药丸阴影留出空间，不被 panel 边缘裁切
        let host = NSHostingView(rootView: card)
        // The content must not resize the window by itself: AppKit would grow it to the right, off the
        // screen, before fitToContent keeps the top-right corner. Below the priority at which a window
        // holds its size (500), above the one of `fittingSize` (50).
        host.sizingOptions = [.intrinsicContentSize]
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            host.setContentHuggingPriority(.init(100), for: axis)
            host.setContentCompressionResistancePriority(.init(100), for: axis)
        }
        panel.contentView = host
        fitToContent()
    }

    /// Sizes the panel to its content, keeping the top-right corner where it is (the stop button stays
    /// put when the pill widens or the list opens below it), then keeps it inside its screen.
    private func fitToContent() {
        guard let panel, let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let old = panel.frame
        guard size.width > 0, size.height > 0, size != old.size else { return }
        var f = NSRect(x: old.maxX - size.width, y: old.maxY - size.height, width: size.width, height: size.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(old) }) ?? FloatingPanelPlacement.targetScreen() {
            let vf = screen.visibleFrame
            f.origin.x = min(max(f.minX, vf.minX), vf.maxX - f.width)
            f.origin.y = min(max(f.minY, vf.minY), vf.maxY - f.height)
        }
        panel.setFrame(f, display: true)
    }

    /// Moves the panel by (current − grab point) in window coordinates. The window's own movement shifts the
    /// next event's window-relative location by the same amount, so the pill stays under the cursor.
    private func drag(_ v: DragGesture.Value) {
        guard let panel else { return }
        var o = panel.frame.origin
        o.x += v.location.x - v.startLocation.x
        o.y -= v.location.y - v.startLocation.y   // SwiftUI y grows downward, AppKit upward
        panel.setFrameOrigin(o)
    }

    /// Follows the mouse with the dragged edge; the top-right corner stays. Measured in screen
    /// coordinates: the window itself changes under the cursor, so view coordinates would jump.
    private func resize(_ edge: RecBadgeSize.Edge, mouse: NSPoint = NSEvent.mouseLocation) {
        guard let panel else { return }
        let start = resizeStart ?? (mouse, size.value)
        resizeStart = start
        let room = panel.screen.map { vf in
            CGSize(width: panel.frame.maxX - vf.visibleFrame.minX, height: panel.frame.maxY - vf.visibleFrame.minY)
        }
        size.value = RecBadgeSize.resized(start.size, edge: edge, dx: mouse.x - start.mouse.x, dy: mouse.y - start.mouse.y,
                                          max: room.map(RecBadgeSize.fitting))
        fitToContent()
    }

    private func endResize() {
        resizeStart = nil
        size.save()
        panel?.saveFrame(usingName: Self.frameKey)
    }

    /// The remembered size may come from a larger display. Not saved: it is back on the larger one.
    private func limitSizeToScreen() {
        guard let panel, let screen = panel.screen ?? FloatingPanelPlacement.targetScreen() else { return }
        size.value = RecBadgeSize.clamp(size.saved, max: RecBadgeSize.fitting(screen.visibleFrame.size))
    }

    /// 无记忆位置（或记忆位置已不在任何屏上）时贴鼠标所在屏右上角（含 14pt 透明留白即视觉边距；visibleFrame 已排除菜单栏）。
    private func placeDefault(_ panel: NSPanel) {
        FloatingPanelPlacement.placeTopRight(panel)
    }
}

/// 录音浮窗药丸：脉冲红点 + 实时计时 + 停止方钮。计时靠 @ObservedObject 自动刷新，浮窗本身不重建。
/// 实时转录开着时：变宽 + 第二行最新的话 + 展开箭头；展开时下方挂转录列表。
struct RecBadgeCard: View {
    @ObservedObject var rec: RecordingController
    @ObservedObject var live: LiveTranscriptController
    let pal: Palette
    let onStop: () -> Void
    let onDrag: (DragGesture.Value) -> Void
    let onDragEnd: () -> Void
    @ObservedObject var size: RecBadgeSize
    let onResize: (RecBadgeSize.Edge) -> Void
    let onResizeEnd: () -> Void

    var body: some View {
        if let row = live.barRow {
            VStack(alignment: .trailing, spacing: 6) {
                livePill(row)
                if live.expanded {
                    LiveTranscriptList(live: live, pal: pal).frame(width: size.value.width, height: size.value.height)
                }
            }
            .overlay { if live.expanded { ResizeEdges(pal: pal, onResize: onResize, onEnd: onResizeEnd) } }
        } else {
            pill
        }
    }

    private var dot: some View { PulsingDot(color: pal.rec) }

    private var clock: some View {
        Text(mmss(Double(rec.recSeconds)))
            .font(.system(size: 13, weight: .semibold)).monospacedDigit()
            .foregroundStyle(pal.text)
    }

    private var stopButton: some View {
        Button(action: onStop) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(.white)
                .frame(width: 8, height: 8)
                .frame(width: 24, height: 24)
                .background(pal.rec, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plainHit).hoverCursor().help("停止录音")
    }

    /// The pill without the live transcript (exactly as before).
    private var pill: some View {
        HStack(spacing: 9) {
            dot
            clock
            stopButton
        }
        .padding(.init(top: 6, leading: 13, bottom: 6, trailing: 7))
        .background(pal.elev, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(pal.borderStrong, lineWidth: 1))
        .contentShape(Capsule(style: .continuous))
        // Whole pill drags the panel; a plain click on the stop button still goes to the button.
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged(onDrag)
            .onEnded { _ in onDragEnd() })
    }

    /// Two rows: dot + clock + chevron + stop, then the newest words.
    private func livePill(_ row: LiveBarRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                dot
                clock
                Spacer(minLength: 8)
                Button { live.expanded.toggle() } label: {
                    Image(systemName: live.expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(pal.text2)
                        .frame(width: 24, height: 24)
                        .background(pal.inset, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plainHit).hoverCursor().help(live.expanded ? "收起实时转录" : "展开实时转录")
                stopButton
            }
            liveText(row)
                .font(.system(size: 12.5))
                .lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
        }
        .padding(.init(top: 6, leading: 13, bottom: 8, trailing: 7))
        .frame(width: size.value.width)
        .background(pal.elev, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(pal.borderStrong, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged(onDrag)
            .onEnded { _ in onDragEnd() })
    }

    /// Settled words in the text colour, the sentence still being spoken lighter (it may still change).
    private func liveText(_ row: LiveBarRow) -> Text {
        switch row {
        case .loading: return Text(LiveBarRow.loadingText).foregroundColor(pal.text2)
        case .waiting: return Text(LiveBarRow.waitingText).foregroundColor(pal.text2)
        case .failed: return Text(LiveBarRow.failedText).foregroundColor(pal.warn)
        case .words(let text, let draft):
            let sep = text.isEmpty || draft.isEmpty ? "" : " "
            return Text(text).foregroundColor(pal.text) + Text(sep + draft).foregroundColor(pal.text3)
        }
    }
}

/// The blinking red dot, animated by Core Animation (in the window server). A SwiftUI `repeatForever`
/// animation re-rendered the overlay on every display refresh: about 80% of a CPU core for as long as a
/// recording ran (measured 2026-12-23; 1% this way). It is also apart from SwiftUI's transactions, so it
/// cannot animate the panel's own moves and resizes.
private struct PulsingDot: View {
    let color: Color
    var body: some View { PulsingDotLayer(color: NSColor(color)).frame(width: 9, height: 9) }
}

private struct PulsingDotLayer: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> DotView { DotView() }
    func updateNSView(_ v: DotView, context: Context) { v.color = color }

    final class DotView: NSView {
        private let dot = CALayer()
        var color = NSColor.red { didSet { if color != oldValue { applyColor() } } }

        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: 9, height: 9))
            wantsLayer = true
            dot.frame = bounds
            dot.cornerRadius = 4.5
            layer?.addSublayer(dot)
            applyColor()
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        /// Clicks and drags belong to the pill.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Core Animation drops running animations when the view leaves its window: start again.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { pulse() }
        }

        private func applyColor() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dot.backgroundColor = color.cgColor
            CATransaction.commit()
        }

        private func pulse() {
            for (key, low) in [("opacity", 0.3), ("transform.scale", 0.8)] {
                let a = CABasicAnimation(keyPath: key)
                a.fromValue = 1
                a.toValue = low
                a.duration = 1.1
                a.autoreverses = true
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false   // keeps blinking after the panel was hidden
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                dot.add(a, forKey: key)
            }
        }
    }
}

/// Width of the live pill and list, and height of the list. Set by dragging the edges, remembered
/// across recordings.
final class RecBadgeSize: ObservableObject {
    enum Edge { case left, bottom, corner }

    static let standard = CGSize(width: 420, height: 240)
    static let minimum = CGSize(width: 320, height: 120)
    static let maximum = CGSize(width: 1000, height: 1000)
    private static let widthKey = "resound.recBadge.liveWidth", heightKey = "resound.recBadge.listHeight"

    @Published var value: CGSize
    private(set) var saved: CGSize

    init() {
        let d = UserDefaults.standard
        let w = d.double(forKey: Self.widthKey), h = d.double(forKey: Self.heightKey)
        saved = Self.clamp(CGSize(width: w > 0 ? w : Self.standard.width, height: h > 0 ? h : Self.standard.height))
        value = saved
    }

    func save() {
        saved = value
        UserDefaults.standard.set(Double(value.width), forKey: Self.widthKey)
        UserDefaults.standard.set(Double(value.height), forKey: Self.heightKey)
    }

    static func clamp(_ s: CGSize, max m: CGSize? = nil) -> CGSize {
        let m = m ?? maximum
        return CGSize(width: Swift.max(minimum.width, min(s.width, m.width, maximum.width)).rounded(),
                      height: Swift.max(minimum.height, min(s.height, m.height, maximum.height)).rounded())
    }

    /// The largest size for a panel of this size: without its transparent margin (14 on each side) and,
    /// above the list, the pill (about 60) and the gap (6).
    static func fitting(_ panel: CGSize) -> CGSize {
        CGSize(width: panel.width - 28, height: panel.height - 28 - 66)
    }

    /// `dx`, `dy`: mouse movement in screen coordinates (y grows upward). Left and down make it larger.
    static func resized(_ s: CGSize, edge: Edge, dx: CGFloat, dy: CGFloat, max m: CGSize?) -> CGSize {
        clamp(CGSize(width: edge == .bottom ? s.width : s.width - dx,
                     height: edge == .left ? s.height : s.height - dy), max: m)
    }
}

/// Strips along the left and bottom edge and the bottom-left corner (with a small grip) that resize the
/// overlay. Inside the card: clicks on the transparent margin around it go to the window behind.
private struct ResizeEdges: View {
    let pal: Palette
    let onResize: (RecBadgeSize.Edge) -> Void
    let onEnd: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ResizeHandle(edge: .left, onResize: onResize, onEnd: onEnd).frame(width: 7).frame(maxHeight: .infinity)
            ResizeHandle(edge: .bottom, onResize: onResize, onEnd: onEnd).frame(height: 7).frame(maxWidth: .infinity)
            ResizeHandle(edge: .corner, onResize: onResize, onEnd: onEnd).frame(width: 18, height: 18)
                .overlay {
                    Path { p in
                        p.move(to: CGPoint(x: 5, y: 6)); p.addLine(to: CGPoint(x: 12, y: 13))
                        p.move(to: CGPoint(x: 5, y: 10)); p.addLine(to: CGPoint(x: 8, y: 13))
                    }
                    .stroke(pal.text3, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                    .allowsHitTesting(false)
                }
                .help("拖动调整大小")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

private struct ResizeHandle: View {
    let edge: RecBadgeSize.Edge
    let onResize: (RecBadgeSize.Edge) -> Void
    let onEnd: () -> Void
    @State private var hovering = false

    private var cursor: NSCursor {
        if #available(macOS 15, *) {
            return .frameResize(position: edge == .left ? .left : edge == .bottom ? .bottom : .bottomLeft, directions: .all)
        }
        return edge == .left ? .resizeLeftRight : edge == .bottom ? .resizeUpDown : .crosshair
    }

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .onHover { h in
                guard h != hovering else { return }
                hovering = h
                if h { cursor.push() } else { NSCursor.pop() }
            }
            .onDisappear { if hovering { hovering = false; NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in onResize(edge) }
                .onEnded { _ in onEnd() })
    }
}
