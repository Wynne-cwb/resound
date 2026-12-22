import SwiftUI
import ResoundCore

/// 设置 › 通用：「录音时实时转录」 and, while it is on (or being prepared), the local runtime: preparing
/// (step and progress), failed (why, 重试), ready (已就绪) or missing (准备). Under it, indented,
/// 「英文译成中文」 (only with the live transcript on) with the translation model in the same states.
/// 准备 / 重试 prepare both (2026-12-22, GuGu's MeetingsPane LiveTranscriptRows in SwiftUI).
struct LiveTranscriptSettings: View {
    @EnvironmentObject var vm: SettingsModel
    @ObservedObject var live = LiveTranscriptController.shared
    @Environment(\.palette) var pal

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("录音时实时转录").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(pal.text)
                    Text("本地模型，只在会上看，不保存；会后完整转写照旧").font(.system(size: 12)).foregroundStyle(pal.text2)
                }
                Spacer()
                SwitchToggle(on: $vm.liveTranscript, pal: pal)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)

            if vm.liveTranscript || live.asrStatus.state == .preparing {
                divider
                runtimeRow
            }
            divider
            translateRow
        }
        .onAppear { live.refreshStatus() }
    }

    private var divider: some View { Rectangle().fill(pal.border).frame(height: 1) }

    // MARK: Runtime (uv venv + Qwen3-ASR)

    private var runtimeRow: some View {
        let s = live.asrStatus
        let title: String = {
            switch s.state {
            case .ready: return "本地转录模型"
            case .preparing: return s.detail ?? "正在准备"
            case .failed: return "本地转录模型没准备好"
            case .missing: return "本地转录模型还没准备"
            }
        }()
        return HStack(spacing: 12) {
            Circle().fill(dotColor(s.state)).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13)).foregroundStyle(pal.text)
                switch s.state {
                case .failed:
                    Text(s.detail ?? "准备时出错了").font(.system(size: 11.5)).foregroundStyle(pal.rec)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                case .missing:
                    Text("第一次要装运行环境、下载模型（约 1GB，需要 uv），之后录音时自动用").font(.system(size: 11.5)).foregroundStyle(pal.text2)
                case .preparing:
                    Text("可以关掉这个窗口，准备好了录音时自动用").font(.system(size: 11.5)).foregroundStyle(pal.text2)
                case .ready:
                    EmptyView()
                }
            }
            Spacer(minLength: 8)
            trailing(s, ariaLabel: "实时转录准备进度")
        }
        .padding(.leading, 30).padding(.trailing, 18).padding(.vertical, 11)
    }

    // MARK: 英文译成中文 (HY-MT1.5)

    private var translateRow: some View {
        let on = vm.liveTranscript
        let s: LiveAsrStore.Status? = on && vm.liveTranslate ? live.mtStatus : nil
        let pct = s?.state == .preparing ? s?.progress.map { Int(($0 * 100).rounded(.down)) } : nil
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("英文译成中文").font(.system(size: 13)).foregroundStyle(on ? pal.text : pal.text3)
                Text("英文为主的句子下面加一行中文；中文为主的不翻。多占约 1.7GB 内存")
                    .font(.system(size: 11.5)).foregroundStyle(pal.text2)
                    .fixedSize(horizontal: false, vertical: true)
                if !on {
                    Text("先打开上面的「录音时实时转录」才能用").font(.system(size: 11.5)).foregroundStyle(pal.text3)
                } else if let s {
                    switch s.state {
                    case .preparing:
                        Text(pct.map { "下载翻译模型 · \($0)%" } ?? (s.detail ?? "正在准备翻译模型"))
                            .font(.system(size: 11.5)).foregroundStyle(pal.text2)
                    case .failed:
                        Text(s.detail ?? "翻译模型没准备好").font(.system(size: 11.5)).foregroundStyle(pal.rec)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    case .missing:
                        Text("第一次要下载翻译模型（约 1.5GB），之后录音时自动用").font(.system(size: 11.5)).foregroundStyle(pal.text2)
                    case .ready:
                        EmptyView()
                    }
                }
            }
            Spacer(minLength: 8)
            if let s { trailing(s, ariaLabel: "翻译模型下载进度") }
            SwitchToggle(on: $vm.liveTranslate, pal: pal, enabled: on)
                .help(on ? "" : "先打开「录音时实时转录」")
        }
        .padding(.leading, 30).padding(.trailing, 18).padding(.vertical, 11)
    }

    // MARK: Shared bits

    private func dotColor(_ s: LiveAsrStore.State) -> Color {
        switch s {
        case .ready: return pal.ok
        case .preparing: return pal.accent
        case .failed: return pal.warn
        case .missing: return pal.text3
        }
    }

    /// Progress bar + percent while preparing, 已就绪 when ready, otherwise 准备 / 重试.
    @ViewBuilder
    private func trailing(_ s: LiveAsrStore.Status, ariaLabel: String) -> some View {
        switch s.state {
        case .preparing:
            if let p = s.progress {
                HStack(spacing: 8) {
                    ProgressView(value: p).progressViewStyle(.linear).tint(pal.accent).frame(width: 90)
                        .accessibilityLabel(ariaLabel)
                    Text("\(Int((p * 100).rounded(.down)))%").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(pal.text2)
                        .frame(width: 34, alignment: .trailing)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        case .ready:
            HStack(spacing: 5) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                Text("已就绪").font(.system(size: 12.5, weight: .semibold))
            }.foregroundStyle(pal.ok)
        case .failed, .missing:
            Button { live.prepare() } label: {
                Text(s.state == .failed ? "重试" : "准备").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 28)
                    .background(pal.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }.buttonStyle(.plainHit).hoverCursor()
        }
    }
}
