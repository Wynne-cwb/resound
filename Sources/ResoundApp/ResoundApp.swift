import SwiftUI
import AppKit

@main
struct ResoundApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppModel()
    @StateObject private var recorder = RecordingController()
    @StateObject private var library = LibraryModel()
    @StateObject private var documents = DocumentsModel()
    @StateObject private var settings = SettingsModel()
    @StateObject private var chat = ChatVM()
    @StateObject private var providers = ProvidersModel()
    @StateObject private var mcp = MCPModel()

    var body: some Scene {
        WindowGroup("Resound", id: "main") {
            RootView()
                .environmentObject(app)
                .environmentObject(recorder)
                .environmentObject(library)
                .environmentObject(documents)
                .environmentObject(settings)
                .environmentObject(chat)
                .environmentObject(providers)
                .environmentObject(mcp)
                .frame(minWidth: 940, minHeight: 620)
                .preferredColorScheme(app.isDark ? .dark : .light)
                .onOpenURL { url in mcp.handleCallback(url) }   // resound://oauth/callback → 完成 OAuth
                .onAppear {
                    recorder.app = app
                    recorder.library = library   // 录完后把说话人识别交给 Library 的后台串行 worker
                    library.app = app
                    library.prefetchCount()      // 侧栏 Library 角标即时正确，不等进 Library 全量加载
                    library.recoverOrphanRecordings()   // 上次退出前没转完的录音：捞回列表顶部可重试
                    documents.app = app
                    documents.load()             // 文档列表启动即载入：侧栏角标 + 录音详情「相关文档」都依赖它
                    settings.app = app
                    providers.app = app
                    providers.load()             // 迁移旧 .env → providers.json；决定是否首启引导
                    app.refreshVaultReady()      // 录音库是否已设（引导门禁的另一半）
                    app.showOnboarding = providers.needsOnboarding || !app.vaultReady
                    settings.load()          // 预载模板等，侧栏 Templates 计数即时正确
                    mcp.app = app
                    mcp.documents = documents   // 外部文档入库后刷新文档列表 + 录音「相关文档」
                    mcp.load()               // 来源注册表 + 助手检测 + resound CLI 路径
                    chat.app = app
                    chat.loadHistory()
                    MeetingPanelController.shared.configure(recorder: recorder, app: app)
                    RecBadgePanelController.shared.configure(recorder: recorder, app: app)
                    LiveTranscriptController.shared.configure()   // 录音时实时转录：运行环境状态 + 开着就准备
                    recorder.startWatching()
                    Perf.start()   // 性能埋点：卡顿看门狗 + body 重算计数 → resound.log
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(app)
                .environmentObject(recorder)
        } label: {
            Image(systemName: recorder.isRecording ? "waveform.circle.fill" : "waveform")
        }
    }
}

/// 菜单栏驻留：状态 + 录音开关 + 模拟会议 + 外观 + 退出（还原设计稿的菜单栏 popover）。
struct MenuBarContent: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var rec: RecordingController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(statusLine).font(.caption)

        Divider()

        Button(rec.isRecording ? "停止录音" : "立即开始录音") {
            activate()
            rec.isRecording ? rec.stopAndIngest() : (rec.isIdle ? rec.startRecording() : ())
        }
        .disabled(rec.isFinishing)   // 只在秒级收尾时禁用；后台转写不再挡下一场录音

        Button("打开 Resound 窗口") { MainWindow.show(using: openWindow) }

        Divider()

        Button(app.isDark ? "切换到浅色" : "切换到深色") { app.toggleTheme() }
        Button("退出 Resound") { NSApp.terminate(nil) }
    }

    private var statusLine: String {
        if rec.isRecording { return "录音中 · \(mmss(Double(rec.recSeconds)))" }
        if rec.isFinishing { return "收尾中…" }
        return "空闲 · 监听中"
    }

    private func activate() { MainWindow.show(using: openWindow) }
}

/// Single entry point that brings the main window back: menu bar item, Dock icon click, `open`.
/// SwiftUI's default reopen handling does not recreate a closed main window here
/// (`applicationShouldOpenUntitledFile` returns false), so every path opens it explicitly.
enum MainWindow {
    /// Captured from the main window's environment at launch; used when no view-provided action is at hand (reopen).
    static var openAction: OpenWindowAction?

    /// A minimized window reports `canBecomeMain == false`, so also match SwiftUI's "<scene id>-AppWindow-N" identifier;
    /// otherwise a minimized main window would be missed and a second one opened.
    static func isMain(_ w: NSWindow) -> Bool {
        let isMainScene = w.canBecomeMain || (w.identifier?.rawValue.hasPrefix("main-AppWindow") ?? false)
        return isMainScene && (w.isVisible || w.isMiniaturized)
    }

    static func show(using action: OpenWindowAction? = nil) {
        NSApp.setActivationPolicy(.regular)   // leave menu-bar-only mode, show in Dock again
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: isMain) {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        } else if let open = action ?? openAction {
            open(id: "main")
        }
    }
}

/// 菜单栏型 App：关掉主窗口不退出、并从 Dock 隐藏(只剩菜单栏图标)；重开窗口时恢复 Dock。
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Dock icon click / `open` on a running app. Handle it ourselves instead of falling back to
    /// AppKit's "open untitled" path, which SwiftUI declines once the main window is closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindow.show()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        BusyReporter.shared.start()   // busy.json 换成本次启动的 pid，安装脚本据此判断能不能退出
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
    }

    @objc private func windowWillClose(_ note: Notification) {
        // Only the main content window counts: menus and floating panels also post willClose,
        // and reacting to those could drop the app to accessory while a reopen is in flight.
        guard let closing = note.object as? NSWindow, closing.canBecomeMain else { return }
        DispatchQueue.main.async {
            let hasMainWindow = NSApp.windows.contains { $0 !== closing && MainWindow.isMain($0) }
            if !hasMainWindow { NSApp.setActivationPolicy(.accessory) }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(recenter(_:)), name: NSWindow.didResizeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(recenter(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    }
    @objc private func recenter(_ note: Notification) {
        if let w = note.object as? NSWindow { centerTrafficLights(w) }
    }
}

/// 把红黄绿交通灯垂直居中到自绘的 46px 标题栏中（标准位置偏上）。
func centerTrafficLights(_ window: NSWindow, barHeight: CGFloat = 46) {
    for t: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
        guard let b = window.standardWindowButton(t), let sv = b.superview else { continue }
        var f = b.frame
        f.origin.y = sv.bounds.height - barHeight / 2 - f.height / 2   // 距窗顶 barHeight/2 居中
        b.setFrameOrigin(f.origin)
    }
}

/// 缩放（撑满/还原）当前主窗口 —— 标题栏双击行为。
func zoomMainWindow() { (NSApp.keyWindow ?? NSApp.mainWindow)?.zoom(nil) }

/// 配置承载窗口：透明标题栏、背景色随主题、可拖拽；窗口出现即恢复 Dock(regular)。
struct WindowConfigurator: NSViewRepresentable {
    var isDark: Bool
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        MainWindow.openAction = context.environment.openWindow
        DispatchQueue.main.async { configure(v.window) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { configure(nsView.window) }
    }
    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // 只让自绘标题栏(TitlebarDragArea)能拖窗——内容区不再跟着整窗跑。
        window.isMovableByWindowBackground = false
        window.backgroundColor = NSColor(Palette.make(dark: isDark).bg)
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        centerTrafficLights(window)
    }
}

func mmss(_ s: Double) -> String {
    let t = max(0, Int(s.rounded())); return String(format: "%d:%02d", t / 60, t % 60)
}
