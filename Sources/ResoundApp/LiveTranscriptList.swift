import SwiftUI
import ResoundCore

/// The live-transcript list under the recording pill (2026-12-22, GuGu's LiveWindow in SwiftUI): a
/// one-line hint, then rows of `mm:ss` + text, the sentence still being spoken last in a muted colour.
/// It follows the newest line; scrolling up stops that and shows 「回到最新」. No speaker labels: this is
/// only for reading along in the meeting, nothing here is saved.
/// With 「英文译成中文」 on, an English line gets its Chinese on a second line in the secondary colour,
/// growing as it streams in (「翻译中…」 until it starts); Chinese lines stay as they are.
struct LiveTranscriptList: View {
    @ObservedObject var live: LiveTranscriptController
    let pal: Palette

    /// Closer than this to the bottom counts as 「at the newest line」.
    private static let followSlack: CGFloat = 24
    private static let bottomID = "live-bottom"
    /// At the newest line only this many lines are laid out: every update lays out the whole list, and
    /// with 600 lines that took 50–100 ms several times a second (2026-12-23).
    private static let recentLines = 100

    @State private var follow = true
    /// The first line shown while scrolled up (seq): fixed then, so the text does not move while reading.
    @State private var heldFrom = 0
    /// 「显示更早的」 was pressed: the line to keep on top once the earlier ones are laid out above it.
    @State private var keepOnTop: Int?
    @State private var last = LiveScrollMetrics(height: -1, minY: 0, viewport: 0)

    private var draft: LiveDraft? {
        guard let d = live.transcript.draft, !d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return d
    }
    private var firstShown: Int { follow ? (live.transcript.lines.suffix(Self.recentLines).first?.seq ?? 0) : heldFrom }
    private var isEmpty: Bool { live.transcript.lines.isEmpty && draft == nil }

    /// What the list says when it has no words to show.
    private var emptyText: String {
        switch live.transcript.state {
        case .failed: return "实时转录中断，录音还在继续"
        case .loading, .off: return LiveBarRow.loadingText
        case .listening: return LiveBarRow.waitingText
        }
    }

    private var title: String {
        if let n = live.transcript.notice { return n.text }
        if !live.translate { return "实时转录 · 仅供会上参考" }
        return live.translateOff ? "实时转录 · 翻译已关" : "实时转录 · 英文译成中文"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 11.5)).foregroundStyle(live.transcript.notice == nil ? pal.text2 : pal.warn)
                Spacer(minLength: 0)
                if live.transcript.state == .failed && !isEmpty {
                    Text("已中断").font(.system(size: 11.5)).foregroundStyle(pal.warn)
                } else if live.translate && live.mtStatus.state == .ready {
                    Text("翻译").font(.system(size: 11.5)).foregroundStyle(pal.text2)
                    SwitchToggle(on: Binding(get: { live.translating }, set: { live.setTranslating($0) }), pal: pal)
                        .scaleEffect(0.7, anchor: .trailing).frame(height: 14)
                        .help(live.translating ? "关掉这次录音的翻译，把内存让出来" : "翻译这次录音后面的英文")
                }
            }
            .padding(.init(top: 9, leading: 14, bottom: 5, trailing: 14))

            if isEmpty {
                Text(emptyText)
                    .font(.system(size: 13)).foregroundStyle(live.transcript.state == .failed ? pal.warn : pal.text2)
                    .padding(.horizontal, 14).padding(.top, 4)
                Spacer(minLength: 0)
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(pal.elev, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(pal.borderStrong, lineWidth: 1))
        // A new recording starts at the newest line again.
        .onChange(of: live.transcript.startedAt) { _, _ in follow = true }
    }

    private func setFollow(_ on: Bool) {
        if !on { heldFrom = firstShown }
        follow = on
    }

    private var list: some View {
        let from = firstShown
        let shown = live.transcript.lines.drop { $0.seq < from }
        let earlier = live.transcript.lines.count - shown.count
        return listBody(shown, earlier: earlier)
    }

    private func listBody(_ shown: ArraySlice<LiveLine>, earlier: Int) -> some View {
        ScrollViewReader { proxy in
            GeometryReader { outer in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {   // not lazy: lazy rows change the content height while scrolling
                    if earlier > 0 {
                        Button {
                            keepOnTop = shown.first?.seq
                            follow = false
                            heldFrom = 0
                        } label: {
                            Text("显示更早的 \(earlier) 句").font(.system(size: 12)).foregroundStyle(pal.accent)
                                .frame(maxWidth: .infinity).frame(height: 22)
                        }
                        .buttonStyle(.plainHit).hoverCursor()
                    }
                    ForEach(shown, id: \.seq) { l in
                        row(time: l.start, text: l.text, muted: false, line: l)
                    }
                    if let d = draft {
                        row(time: d.start, text: d.text, muted: true, line: nil)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.init(top: 0, leading: 14, bottom: 10, trailing: 14))
                // Read here, not through a PreferenceKey: a preference set inside the ScrollView reached
                // .onPreferenceChange outside it only once (macOS 27), so the list never followed.
                .background(GeometryReader { g in
                    let m = LiveScrollMetrics(height: g.size.height, minY: g.frame(in: .named("live-scroll")).minY,
                                              viewport: outer.size.height)
                    Color.clear
                        .onAppear { metricsChanged(m, proxy) }
                        .onChange(of: m) { _, m in metricsChanged(m, proxy) }
                })
            }
            .coordinateSpace(name: "live-scroll")
            .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .overlay(alignment: .bottomTrailing) {
                if !follow {
                    Button {
                        follow = true
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            Text("回到最新").font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(pal.accent)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(pal.elev, in: Capsule(style: .continuous))
                        .overlay(Capsule(style: .continuous).strokeBorder(pal.borderStrong, lineWidth: 1))
                        .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                    }
                    .buttonStyle(.plainHit).hoverCursor()
                    .padding(.trailing, 12).padding(.bottom, 10)
                }
            }
            }
        }
    }

    private func metricsChanged(_ m: LiveScrollMetrics, _ proxy: ScrollViewProxy) {
        defer { last = m }
        let atEnd = m.height + m.minY - m.viewport < Self.followSlack
        if m.height != last.height || m.viewport != last.viewport {
            // New words, a resize (or a first layout): stay at the newest line unless I scrolled up.
            if m.height == last.height && atEnd { setFollow(true) }
            if let top = keepOnTop {
                keepOnTop = nil
                DispatchQueue.main.async { proxy.scrollTo(top, anchor: .top) }
            }
            if follow { DispatchQueue.main.async { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
            return
        }
        // Same content, moved: the user scrolled. Back at the end follows again.
        if atEnd != follow { setFollow(atEnd) }
    }

    /// `mm:ss` + the text; under an English line (translation on) its Chinese or 「翻译中…」.
    private func row(time: Double, text: String, muted: Bool, line: LiveLine?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(LiveTranscript.clock(time))
                .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(pal.text2)
                .frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(text).font(.system(size: 13)).foregroundStyle(muted ? pal.text2 : pal.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let l = line, l.translate == true {
                    let zh = l.zh?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(zh.isEmpty ? "翻译中…" : zh)
                        .font(.system(size: 13)).foregroundStyle(zh.isEmpty ? pal.text3 : pal.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Height of the list content, its top edge in the scroll view (negative once scrolled down) and the
/// visible height.
private struct LiveScrollMetrics: Equatable {
    var height: CGFloat
    var minY: CGFloat
    var viewport: CGFloat
}
