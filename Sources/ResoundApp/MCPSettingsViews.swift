import SwiftUI
import ResoundCore

// MARK: - 设置 › Agent 接入

struct AgentContent: View {
    @EnvironmentObject var mcp: MCPModel
    @Environment(\.palette) var pal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Agent 接入").font(.system(size: 24, weight: .bold)).foregroundStyle(pal.text)
                Text("在 Claude Code 或 Codex 里直接问会议内容。问答不再放在 Resound 里。")
                    .font(.system(size: 13.5)).foregroundStyle(pal.text2).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }

            serviceCard.padding(.top, 20)

            sectionTitle("安装到").padding(.top, 28)
            VStack(spacing: 10) { ForEach(MCPClientKind.allCases, id: \.self) { clientRow($0) } }.padding(.top, 14)

            manualInstall.padding(.top, 14)

            sectionTitle("agent 会拿到什么").padding(.top, 28)
            VStack(spacing: 0) {
                part("日历", "日程标题、时间、参会人、议程和链接")
                part("补充说明", "你在会议右侧写的文字")
                part("摘要", "按模板整理的结论、讨论和待办")
                part("转录", "带时间和说话人的完整文字", last: true)
            }
            .background(pal.elev, in: RoundedRectangle(cornerRadius: 16, style: .continuous)).stroke(pal.border, corner: 16)
            .padding(.top, 12)
        }
    }

    private var serviceCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                ZStack { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(pal.accentSoft)
                    Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 17, weight: .semibold)).foregroundStyle(pal.accentText) }.frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text("让 agent 读取会议").font(.system(size: 14.5, weight: .bold)).foregroundStyle(pal.text)
                    HStack(spacing: 7) {
                        Circle().fill(mcp.serverEnabled ? pal.ok : pal.text3).frame(width: 7, height: 7)
                        Text(mcp.serverEnabled ? "已开启，只在这台 Mac 上运行" : "已关闭").font(.system(size: 12.5)).foregroundStyle(pal.text2)
                    }
                }
                Spacer(minLength: 0)
                SwitchToggle(on: Binding(get: { mcp.serverEnabled }, set: { mcp.toggleServer($0) }), pal: pal)
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            if mcp.serverEnabled {
                HStack(spacing: 10) {
                    Text("本地端点").font(.system(size: 11, weight: .semibold)).tracking(0.5).foregroundStyle(pal.text3)
                    Text("stdio · \(mcp.serverCommand)").font(.system(size: 12, design: .monospaced)).foregroundStyle(pal.text).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18).padding(.vertical, 11).background(pal.inset)
                .overlay(alignment: .top) { Rectangle().fill(pal.border).frame(height: 1) }
            }
        }
        .background(pal.elev, in: RoundedRectangle(cornerRadius: 16, style: .continuous)).stroke(pal.border, corner: 16)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func clientRow(_ kind: MCPClientKind) -> some View {
        let detected = mcp.clientDetected[kind] ?? false
        let installed = mcp.clientInstalled[kind] ?? false
        let installing = mcp.installing == kind
        return HStack(spacing: 12) {
            ZStack { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(pal.inset).stroke(pal.border, corner: 9)
                Image(systemName: "terminal").font(.system(size: 15)).foregroundStyle(pal.text2) }.frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.displayName).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(pal.text)
                Text(!detected ? "未在本机检测到 · 用下方命令手动安装" : (installed ? "已连接" : "已检测到 · 未安装"))
                    .font(.system(size: 11.5)).foregroundStyle(!detected ? pal.text3 : (installed ? pal.ok : pal.text2))
            }
            Spacer(minLength: 0)
            if installing {
                HStack(spacing: 7) { Spinner(size: 13, color: pal.accent); Text("安装中…").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(pal.text2) }
            } else if installed {
                HStack(spacing: 6) { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)); Text("已安装").font(.system(size: 12.5, weight: .semibold)) }
                    .foregroundStyle(pal.ok).padding(.horizontal, 13).frame(height: 32).background(pal.ok.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                Button { mcp.uninstall(kind) } label: { Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(pal.text3).frame(width: 32, height: 32) }.buttonStyle(.plainHit).hoverCursor()
            } else if detected {
                Button { mcp.install(kind) } label: {
                    HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 12, weight: .bold)); Text("一键安装").font(.system(size: 12.5, weight: .semibold)) }
                        .foregroundStyle(.white).padding(.horizontal, 15).frame(height: 32).background(pal.accentFill, in: Capsule(style: .continuous))
                }.buttonStyle(.plainHit).hoverCursor()
            } else {
                Text("未检测到").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(pal.text3)
                    .padding(.horizontal, 13).frame(height: 32).background(pal.inset, in: RoundedRectangle(cornerRadius: 8)).stroke(pal.border, corner: 8)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 12)
        .background(detected ? pal.elev : pal.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).stroke(pal.border, corner: 12)
        .opacity(detected ? 1 : 0.75)
    }

    @ViewBuilder private var manualInstall: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.15)) { mcp.manualOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).rotationEffect(.degrees(mcp.manualOpen ? 0 : -90))
                    Text("手动安装命令").font(.system(size: 12.5, weight: .semibold))
                }.foregroundStyle(pal.text2).contentShape(Rectangle())
            }.buttonStyle(.plainHit).hoverCursor()
            if mcp.manualOpen {
                VStack(spacing: 11) { ForEach(MCPClientKind.allCases, id: \.self) { manualCmdRow($0) } }.padding(.top, 11)
            }
        }
    }

    private func manualCmdRow(_ kind: MCPClientKind) -> some View {
        let cmd = mcp.manualCommand(kind)
        return VStack(alignment: .leading, spacing: 6) {
            Text(kind.displayName).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(pal.text2)
            HStack(spacing: 0) {
                Text(cmd).font(.system(size: 12, design: .monospaced)).foregroundStyle(pal.text).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 13).frame(maxWidth: .infinity, alignment: .leading)
                Button { mcp.copyCommand(cmd) } label: { Image(systemName: "doc.on.doc").font(.system(size: 14)).foregroundStyle(pal.text2).frame(width: 42, height: 42).background(pal.elev) }
                    .buttonStyle(.plainHit).hoverCursor().overlay(alignment: .leading) { Rectangle().fill(pal.border).frame(width: 1) }
            }
            .background(pal.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).stroke(pal.border, corner: 10)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func sectionTitle(_ label: String) -> some View {
        Text(label).font(.system(size: 14, weight: .bold)).foregroundStyle(pal.text)
    }

    private func part(_ name: String, _ detail: String, last: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(pal.text).frame(width: 72, alignment: .leading)
            Text(detail).font(.system(size: 13.5)).foregroundStyle(pal.text2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(pal.border).frame(height: 1).padding(.horizontal, 18) } }
    }
}
