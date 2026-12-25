import SwiftUI
import AppKit
import Combine

/// 屏幕级会议检测弹窗：独立浮动 NSPanel,贴屏幕右上角,跨 Space/全屏可见,
/// 即使主窗口最小化/关闭(App 仍在菜单栏后台运行)也能弹出。
@MainActor
final class MeetingPanelController {
    static let shared = MeetingPanelController()

    private enum Mode { case start, stop }
    private var mode: Mode = .start
    private var panel: NSPanel?
    private var recorder: RecordingController?
    private var app: AppModel?
    private var cancellables = Set<AnyCancellable>()
    private var configured = false

    /// 在 App 启动后调用一次（idempotent）；订阅活在单例里,不随窗口销毁。
    func configure(recorder: RecordingController, app: AppModel) {
        guard !configured else { return }
        configured = true
        self.recorder = recorder
        self.app = app
        // 开始弹窗(meetingDetected) 与 停止弹窗(promptStop) 共用此浮窗 → 两个状态都触发 refresh。
        recorder.$phase.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        recorder.$promptStop.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        // 主题切换时若正显示则重建样式
        app.$isDark
            .dropFirst()
            .sink { [weak self] _ in if self?.panel?.isVisible == true { self?.rebuildContent() } }
            .store(in: &cancellables)
        // Display plugged/unplugged/rearranged while the popup is up: re-pin it to a live screen.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in if self?.panel?.isVisible == true { self?.reposition() } }
            .store(in: &cancellables)
    }

    /// 按当前录音状态决定显示「开始」/「停止」卡片或隐藏。
    private func refresh() {
        guard let recorder else { return }
        if case .meetingDetected = recorder.phase { mode = .start; show() }
        else if recorder.promptStop { mode = .stop; show() }
        else { hide() }
    }

    private func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        rebuildContent()
        reposition()
        panel.orderFrontRegardless()
    }

    private func hide() { panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 180),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovableByWindowBackground = false
        p.hidesOnDeactivate = false
        return p
    }

    private func rebuildContent() {
        guard let panel, let recorder, let app else { return }
        let title = recorder.meetingTitle?.trimmingCharacters(in: .whitespaces)
        let isStop = (mode == .stop)
        let card = MeetingPopupCard(
            pal: .make(dark: app.isDark),
            headline: isStop ? "会议已结束" : "会议已开始",
            subtitle: isStop ? "停止录音并转写吗？"
                             : (title?.isEmpty == false ? title! : "现在开始录音吗？"),
            primaryTitle: isStop ? "停止录音" : "开始录音",
            secondaryTitle: isStop ? "继续录音" : "这次不录",
            isStop: isStop,
            onPrimary: { [weak recorder] in
                isStop ? recorder?.confirmStopFromPrompt() : recorder?.startRecording(fromMeeting: true)
            },
            onSecondary: { [weak recorder] in
                isStop ? recorder?.dismissStopPrompt() : recorder?.ignorePrompt()
            })
            .fixedSize()
            .padding(.init(top: 14, leading: 14, bottom: 14, trailing: 14))   // 扁平无阴影,仅留屏幕边距
        let host = NSHostingView(rootView: card)
        panel.appearance = NSAppearance(named: app.isDark ? .darkAqua : .aqua)   // the glass follows the app theme, not the system
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        panel.setContentSize(size)
        panel.contentView = host
    }

    /// 贴鼠标所在屏右上角(panel 含透明留白即视觉边距)；不用 NSScreen.main——后台 App 的 main 可能是用户没在看的那块屏。
    private func reposition() {
        guard let panel else { return }
        FloatingPanelPlacement.placeTopRight(panel)
    }
}

/// 弹窗卡片（屏幕级浮窗与窗口内复用同一外观）。开始/停止两态共用：
/// 停止态主按钮用「录音红」以示区别，图标改为停止圆点。
struct MeetingPopupCard: View {
    let pal: Palette
    var headline: String = "会议已开始"
    var subtitle: String = "现在开始录音吗？"
    var primaryTitle: String = "开始录音"
    var secondaryTitle: String = "这次不录"
    var isStop: Bool = false
    let onPrimary: () -> Void
    let onSecondary: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(.system(size: 13)).foregroundStyle(pal.text2)
                Text(subtitle).font(.system(size: 16, weight: .semibold)).foregroundStyle(pal.text)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(action: onPrimary) {
                    Text(primaryTitle).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background(isStop ? pal.recFill : pal.accentFill, in: Capsule(style: .continuous))
                }.buttonStyle(.plainHit).hoverCursor()
                Button(action: onSecondary) {
                    Text(secondaryTitle).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(pal.text)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background(pal.fill, in: Capsule(style: .continuous)).contentShape(Capsule(style: .continuous))
                }.buttonStyle(.plainHit).hoverCursor()
            }
        }
        .padding(18).frame(width: 320)
        .glass(pal, in: RoundedRectangle(cornerRadius: 26, style: .continuous), tint: pal.panelTint)
    }
}
