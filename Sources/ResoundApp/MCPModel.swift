import SwiftUI
import AppKit
import ResoundCore

/// 「Agent 接入」的 App 状态：把 Resound 作为 MCP 服务器装到 Claude Code / Codex，服务开关与安装命令。
@MainActor
final class MCPModel: ObservableObject {
    weak var app: AppModel?


    @Published var serverEnabled: Bool
    @Published var clientDetected: [MCPClientKind: Bool] = [:]
    @Published var clientInstalled: [MCPClientKind: Bool] = [:]
    @Published var installing: MCPClientKind?
    @Published var manualOpen = false

    /// 安装命令里写入的 resound CLI 路径（随包分发优先，回退 PATH）。
    private(set) var resoundPath: String?
    var serverCommand: String {
        let path = resoundPath ?? "resound"
        return "\(shellQuote(path)) mcp serve"
    }

    init() {
        serverEnabled = MCPServerSettings.load().enabled
    }

    // MARK: 启动加载

    func load() {
        let macOSDir = Bundle.main.executableURL?.deletingLastPathComponent()
        Task { [weak self] in
            let probe = await Task.detached(priority: .utility) { () -> (String?, [MCPClientKind: Bool], [MCPClientKind: Bool]) in
                let path = MCPInstall.appResoundPath(bundleMacOSDir: macOSDir)
                var detected: [MCPClientKind: Bool] = [:]
                var installed: [MCPClientKind: Bool] = [:]
                for k in MCPClientKind.allCases {
                    let d = MCPInstall.isClientDetected(k)
                    detected[k] = d
                    installed[k] = d ? MCPInstall.isServerInstalled(k) : false
                }
                return (path, detected, installed)
            }.value
            guard let self else { return }
            self.resoundPath = probe.0
            self.clientDetected = probe.1
            self.clientInstalled = probe.2
        }
    }

    // MARK: 服务器开关 / 安装

    func toggleServer(_ on: Bool) {
        serverEnabled = on
        var s = MCPServerSettings.load()   // keeps the fields this page no longer shows
        s.enabled = on
        s.save()
        app?.toast(on ? "已开启 Resound MCP 服务" : "已停止 Resound MCP 服务")
    }
    func install(_ kind: MCPClientKind) {
        guard installing == nil else { return }
        installing = kind
        let path = resoundPath
        Task { [weak self] in
            let result: String? = await Task.detached(priority: .userInitiated) {
                do { try MCPInstall.install(kind, resoundPath: path); return nil }
                catch { return String(describing: error) }
            }.value
            guard let self else { return }
            self.installing = nil
            if result == nil { self.clientInstalled[kind] = true; self.app?.toast("\(kind.displayName) 已安装 Resound MCP") }
            else { self.app?.toast("安装失败：\(self.shortErr(NSError(domain: "", code: 0, userInfo: [NSLocalizedDescriptionKey: result ?? ""])))") }
        }
    }

    func uninstall(_ kind: MCPClientKind) {
        Task { [weak self] in
            await Task.detached(priority: .userInitiated) { try? MCPInstall.uninstall(kind) }.value
            guard let self else { return }
            self.clientInstalled[kind] = false
            self.app?.toast("已从 \(kind.displayName) 移除")
        }
    }

    func manualCommand(_ kind: MCPClientKind) -> String {
        MCPInstall.installCommand(kind, resoundPath: resoundPath ?? "resound")
    }
    func copyCommand(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        app?.toast("已复制命令")
    }

    // MARK: helpers

    private func shortErr(_ error: Error) -> String {
        let s = (error as NSError).localizedDescription
        return s.count > 80 ? String(s.prefix(80)) + "…" : s
    }
}
