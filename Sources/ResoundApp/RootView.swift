import SwiftUI
import AppKit
import ResoundCore

struct RootView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let _ = Perf.body("RootView")
        let pal = app.palette
        ZStack {
            if app.showOnboarding {
                pal.bg
                OnboardingView()
            } else {
                GlassSplit(pal: pal, sideWidth: 268) { LibrarySidebar() } content: { LibraryDetail() }
                    .onAppear { library.load() }   // 引导完成、选好录音库之后才扫盘
            }
            LibraryOverlays()
            ToastHost()
        }
        .environment(\.palette, pal)
        .tint(pal.accentFill)   // system menus and controls: not the system blue
        .background(WindowConfigurator(isDark: app.isDark))
        .ignoresSafeArea()
        .onChange(of: app.libraryReloadToken) { _, _ in library.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in library.flushNote() }
    }
}

/// 没有打包图标时的合成标识。
struct SidebarLogo: View {
    var pal: Palette
    var size: CGFloat = 30
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(pal.accentSoft)
            WaveMark(pal: pal, height: size * 0.47, bars: [5, 11, 7, 13])
        }
        .frame(width: size, height: size)
    }
}
