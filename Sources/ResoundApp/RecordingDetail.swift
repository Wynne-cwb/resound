import SwiftUI
import ResoundCore

// 会议详情：摘要 / 转录 + 右侧信息栏（日历、补充说明）。正文不透明，工具栏和播放条是浮在上面的玻璃。

struct LibraryDetail: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    @AppStorage("resound.inspector.open") private var inspectorOpen = true

    var body: some View {
        let _ = Perf.body("LibraryDetail")
        if let rec = vm.selected {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    RecordingPane(rec: rec, inspectorOpen: $inspectorOpen)
                    if inspectorOpen {
                        Rectangle().fill(pal.border).frame(width: 1)
                        MeetingInspector(rec: rec).frame(width: geo.size.width < 960 ? 272 : 316)
                    }
                }
            }
        } else {
            VStack(spacing: 14) {
                WaveMark(pal: pal, height: 40, color: pal.text3)
                Text(vm.loadError ?? (vm.recordings.isEmpty ? "正在载入录音…" : "选一场会议")).font(.system(size: 14)).foregroundStyle(pal.text2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(TitlebarDragArea())
        }
    }
}

private struct RecordingPane: View {
    let rec: RecordingSummary
    @Binding var inspectorOpen: Bool
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    var body: some View {
        ZStack(alignment: .top) {
            DetailScroll(rec: rec)
            // 正文滚到工具栏下面时淡出，标题和按钮不会叠在一起
            LinearGradient(colors: [pal.bg, pal.bg.opacity(0.9), pal.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 72).allowsHitTesting(false)
            VStack(spacing: 8) {
                DetailToolbar(rec: rec, inspectorOpen: $inspectorOpen)
                if vm.findOpen { FindBar() }
            }
            PlayerPill(rec: rec)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.horizontal, 16).padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background { Button("") { vm.openFind() }.keyboardShortcut("f", modifiers: .command).hidden() }
    }
}

// MARK: - 工具栏

private struct DetailToolbar: View {
    let rec: RecordingSummary
    @Binding var inspectorOpen: Bool
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    var body: some View {
        @Bindable var vm = vm
        ZStack {
            GlassSegments(pal: pal, items: [(LibraryModel.DetailTab.summary, "摘要"), (.transcript, "转录")], selection: $vm.tab)
            HStack {
                Spacer(minLength: 0)
                GlassToolGroup(pal: pal) {
                    Button { vm.findOpen ? vm.closeFind() : vm.openFind() } label: { ToolIcon(pal: pal, icon: "magnifyingglass", on: vm.findOpen) }
                        .buttonStyle(.plainHit).help("查找与替换（⌘F）").accessibilityLabel("查找与替换")
                    if vm.summaryText != nil { TemplateMenu(rec: rec) }
                    Menu { RecordingActions(rec: rec) } label: { ToolIcon(pal: pal, icon: "ellipsis") }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .help("移动、重命名、删除").accessibilityLabel("更多操作")
                    Button { inspectorOpen.toggle() } label: { ToolIcon(pal: pal, icon: "sidebar.right", on: inspectorOpen) }
                        .buttonStyle(.plainHit).help(inspectorOpen ? "收起会议信息" : "显示会议信息").accessibilityLabel("会议信息")
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 12)
        .background(TitlebarDragArea())
        .onTapGesture(count: 2) { zoomMainWindow() }
    }
}

/// 重新生成摘要：选一个模板就用它重做；当前用的打勾。
private struct TemplateMenu: View {
    let rec: RecordingSummary
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    var body: some View {
        if vm.summarizing {
            Spinner(size: 14, color: pal.accent).frame(width: 34, height: 32)
        } else {
            Menu {
                SwiftUI.Section("用这个模板重新生成") {
                    let current = vm.currentTemplateId()
                    ForEach(SummaryTemplateStore.load()) { t in
                        Button { vm.chooseTemplate(t.id) } label: {
                            if t.id == current { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
                        }
                    }
                }
            } label: { ToolIcon(pal: pal, icon: "arrow.clockwise") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("重新生成摘要").accessibilityLabel("重新生成摘要")
        }
    }
}

private struct FindBar: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var vm = vm
        HStack(spacing: 8) {
            field("在\(vm.findScopeLabel)中查找", text: $vm.findQuery).focused($focused)
                .overlay(alignment: .trailing) {
                    if !vm.findQuery.isEmpty {
                        Text("\(vm.findMatchCount)").font(.system(size: 12)).monospacedDigit().foregroundStyle(pal.text2).padding(.trailing, 12)
                    }
                }
            field("替换为", text: $vm.replaceText)
            Button { vm.replaceAll() } label: { PrimaryPill(pal: pal, title: "全部替换", height: 30) }
                .buttonStyle(.plainHit).disabled(vm.findMatchCount == 0).opacity(vm.findMatchCount == 0 ? 0.5 : 1)
            if vm.reindexing { Spinner(size: 13, color: pal.accent).help("正在把更正同步进检索") }
            Button { vm.closeFind() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(pal.text2).frame(width: 26, height: 30)
            }.buttonStyle(.plainHit).keyboardShortcut(.cancelAction).accessibilityLabel("关闭查找")
        }
        .padding(7)
        .glass(pal, in: Capsule(style: .continuous))
        .padding(.horizontal, 16).frame(maxWidth: 620)
        .onAppear { focused = true }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        PlainField(prompt, text: text).font(.system(size: 13)).foregroundStyle(pal.text)
            .padding(.horizontal, 12).frame(height: 30).background(pal.fill, in: Capsule(style: .continuous))
    }
}

// MARK: - 正文

private struct DetailScroll: View {
    let rec: RecordingSummary
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    var body: some View {
        let _ = Perf.body("DetailScroll")
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(rec.title).font(.system(size: 27, weight: .bold)).foregroundStyle(pal.text).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(fullDate(rec.recordedAt)) · \(mmss(Double(rec.durationSec)))")
                        .font(.system(size: 13.5)).monospacedDigit().foregroundStyle(pal.text2).padding(.top, 7).padding(.bottom, 20)
                    if vm.loadingDetail {
                        HStack(spacing: 10) { Spinner(size: 16, color: pal.accent); Text("正在载入…").font(.system(size: 14)).foregroundStyle(pal.text2) }
                            .padding(.top, 12)
                    } else if vm.tab == .summary { SummaryTab() }
                    else { TranscriptTab() }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 40).padding(.top, vm.findOpen ? 130 : 84).padding(.bottom, 110)
            }
            .onChange(of: vm.findQuery) { _, _ in
                // 不加动画：长转录里动画滚动会让 LazyVStack 一次建出沿途所有行（原 14s 卡死元凶）。
                if let id = vm.firstMatchLineID() { proxy.scrollTo(id, anchor: .center) }
            }
            // 跳转目标可能在本视图挂载前就定好了，单靠一处 onChange 会漏，故三处都触发。
            .onChange(of: vm.scrollToLine) { _, _ in jump(proxy) }
            .onChange(of: vm.flatLines.count) { _, _ in jump(proxy) }
            .onAppear { jump(proxy) }
        }
        .id(rec.id)   // 换一场会议从顶部开始
    }

    private func jump(_ proxy: ScrollViewProxy) {
        guard let id = vm.scrollToLine, !vm.flatLines.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard vm.scrollToLine == id else { return }   // 期间又跳了别处
            proxy.scrollTo(id, anchor: .center)
            vm.scrollToLine = nil
        }
    }
}

// MARK: - 摘要

private struct SummaryTab: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    var body: some View {
        if vm.identifyingSelected && vm.summaryText == nil {
            state("正在识别说话人…", "完成后会自动生成带姓名的摘要。转录现在就可以看。", busy: true)
        } else if vm.summarizing {
            state("正在生成摘要…", "用的是「\(templateName)」模板。", busy: true)
        } else if let text = vm.summaryText {
            SummaryMarkdown(text: text, pal: pal, highlight: vm.findOpen ? vm.findQuery : "")
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                state("还没有摘要", "选一个模板，把这场会议整理成结论、讨论和待办。日历和补充说明会一起用上。", busy: false)
                HStack(spacing: 10) {
                    Menu(templateName) {
                        ForEach(SummaryTemplateStore.load()) { t in Button(t.name) { vm.chooseTemplate(t.id) } }
                    }
                    .fixedSize()
                    Button { vm.generateSummary() } label: { PrimaryPill(pal: pal, title: "生成摘要") }.buttonStyle(.plainHit)
                }
            }
        }
    }

    private var templateName: String { SummaryTemplateStore.load().first { $0.id == vm.currentTemplateId() }?.name ?? "默认" }

    private func state(_ title: String, _ detail: String, busy: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if busy { Spinner(size: 18, color: pal.accent).padding(.top, 2) }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(pal.text)
                Text(detail).font(.system(size: 13.5)).foregroundStyle(pal.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 8)
    }
}

// MARK: - 转录

private struct TranscriptTab: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if vm.hasSpeakers { SpeakerStrip() } else { identify }
            TranscriptLines()
        }
    }

    @ViewBuilder private var identify: some View {
        HStack(spacing: 12) {
            if vm.identifyingSelected || vm.analyzing {
                Spinner(size: 15, color: pal.accent)
                Text("正在识别说话人，完成后每句会标上名字。").font(.system(size: 13.5)).foregroundStyle(pal.text2)
            } else {
                Text("还没识别说话人").font(.system(size: 13.5)).foregroundStyle(pal.text2)
                Button { vm.analyze() } label: { PrimaryPill(pal: pal, title: "识别说话人", height: 30) }.buttonStyle(.plainHit)
            }
        }
    }
}

/// 说话人一排：点名字可以试听、命名或改成别人。
private struct SpeakerStrip: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(vm.speakers) { SpeakerChip(sp: $0) }
            if vm.analyzing {
                HStack(spacing: 6) { Spinner(size: 11, color: pal.accent); Text("识别中…").font(.system(size: 12.5)).foregroundStyle(pal.text2) }
                    .padding(.horizontal, 10).frame(height: 30)
            } else {
                Button { vm.reidentify() } label: {
                    Text("重新识别").font(.system(size: 12.5, weight: .medium)).foregroundStyle(pal.accentText)
                        .padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
                }.buttonStyle(.plainHit).help("用已记住的声音合并重复的说话人，并套上真名")
            }
        }
    }
}

private struct SpeakerChip: View {
    let sp: LibraryModel.SpeakerStat
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 7) {
                if vm.namingInProgress == sp.label { Spinner(size: 12, color: pal.accent).frame(width: 22, height: 22) }
                else { SpeakerDot(name: sp.name, anon: sp.isAnon, size: 22, pal: pal) }
                Text(sp.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(pal.text)
                Text("\(sp.pct)%").font(.system(size: 12)).monospacedDigit().foregroundStyle(pal.text2)
            }
            .padding(.leading, 4).padding(.trailing, 11).frame(height: 30)
            .background(pal.fill, in: Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plainHit)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(sp.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(pal.text)
                    Text("说了 \(sp.lineCount) 句，占 \(sp.pct)%\(sp.isKnown ? "。已记住声音" : "")").font(.system(size: 12.5)).foregroundStyle(pal.text2)
                }
                HStack(spacing: 8) {
                    Button { vm.playSpeakerSample(sp.label) } label: {
                        SecondaryPill(pal: pal, title: vm.samplingSpeaker == sp.label ? "停止试听" : "试听", height: 30)
                    }.buttonStyle(.plainHit)
                    Button { open = false; vm.openRenameSpeaker(sp.label) } label: {
                        PrimaryPill(pal: pal, title: sp.isAnon ? "命名" : "认错了，改名", height: 30)
                    }.buttonStyle(.plainHit)
                }
            }
            .padding(16)
        }
    }
}

struct SpeakerDot: View {
    let name: String
    let anon: Bool
    let size: CGFloat
    let pal: Palette
    var body: some View {
        Text(anon ? "?" : String(name.prefix(1))).font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(anon ? pal.text2 : .white)
            .frame(width: size, height: size)
            .background(anon ? pal.fill : speakerFill(name), in: Circle())
    }
}

/// 按名字的稳定哈希（djb2）取色：同一个人在哪场会、重启后都同色。`String.hashValue` 每次启动种子不同，不能用。
private func speakerHue(_ name: String) -> Int {
    var h: UInt64 = 5381
    for b in name.utf8 { h = (h &* 33) &+ UInt64(b) }
    return Int(h % 5)
}
/// 头像底色（上面放白字）。
func speakerFill(_ name: String) -> Color {
    [0xb23f12, 0x7a4a9e, 0x1f7550, 0x2a5fae, 0x9c3a66].map { Color(hex: $0) }[speakerHue(name)]
}
/// 名字文字色，深浅两套都够对比度。
private func speakerText(_ name: String, dark: Bool) -> Color {
    guard dark else { return speakerFill(name) }
    return [0xffa67c, 0xd3aef0, 0x8edcb8, 0x9cc0ff, 0xf5a6c6].map { Color(hex: $0) }[speakerHue(name)]
}

/// 单层 LazyVStack：每行独立懒加载，scrollTo(line.id) 一定找得到。
private struct TranscriptLines: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    var body: some View {
        let _ = Perf.body("TranscriptLines")
        let q = vm.findOpen ? vm.findQuery : ""
        let active = vm.activeLineID
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(vm.flatLines) { item in
                TranscriptRow(item: item, active: active == item.id, query: q, pal: pal,
                              onSeek: { vm.seek(to: item.line.start) }, onName: { vm.openRenameSpeaker($0) })
                    .equatable()
            }
        }
        .padding(.horizontal, -14)
    }
}

/// 转录的一行。只比较会影响画面的值，播放时跨行、查找时才重算相关的几行。
private struct TranscriptRow: View, Equatable {
    let item: LibraryModel.FlatLine
    let active: Bool
    let query: String
    let pal: Palette
    let onSeek: () -> Void
    let onName: (String) -> Void
    @State private var hover = false

    static func == (a: TranscriptRow, b: TranscriptRow) -> Bool {
        a.item == b.item && a.active == b.active && a.query == b.query && a.pal.isDark == b.pal.isDark
    }

    var body: some View {
        let _ = Perf.body("TranscriptRow")
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(mmss(item.line.start)).font(.system(size: 12)).monospacedDigit().foregroundStyle(pal.text2)
                .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if let who = item.chip {
                    Button { onName(who) } label: {
                        Text(who).font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(LibraryModel.isAnon(who) ? pal.text2 : speakerText(who, dark: pal.isDark))
                    }.buttonStyle(.plain).help("命名或改成别人")
                }
                (query.isEmpty ? Text(item.line.text) : highlightedText(item.line.text, query: query, pal: pal))
                    .font(.system(size: 14.5)).foregroundStyle(pal.text).lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(active ? pal.accentSoft : (hover ? pal.hover : .clear), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, item.chip == nil ? 0 : 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSeek)
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
}

// MARK: - 播放条

/// 观察 `Playhead`（每 0.25 秒一次），只有这一条跟着跳，不波及正文。
private struct PlayerPill: View {
    let rec: RecordingSummary
    @Environment(LibraryModel.self) private var vm
    var body: some View { PlayerPillBody(rec: rec, playhead: vm.playhead) }
}

private struct PlayerPillBody: View {
    let rec: RecordingSummary
    @ObservedObject var playhead: LibraryModel.Playhead
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    var body: some View {
        HStack(spacing: 13) {
            Button { vm.togglePlay() } label: {
                Group {
                    if vm.decodingAudio { Spinner(size: 15, color: pal.text) }
                    else { Image(systemName: vm.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(pal.text) }
                }
                .frame(width: 40, height: 40).background(pal.selected, in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plainHit).disabled(vm.decodingAudio).accessibilityLabel(vm.isPlaying ? "暂停" : "播放")
            Text(mmss(playhead.time)).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(pal.text)
            Scrubber(value: playhead.time, total: max(vm.duration, 0.1), pal: pal,
                     onBegin: { vm.scrubBegan() }, onChange: { vm.scrub(to: $0) }, onEnd: { vm.scrubEnded(to: $0) })
                .frame(height: 24)
            Text(mmss(max(vm.duration, Double(rec.durationSec)))).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(pal.text2)
            Button { vm.cyclePlaybackRate() } label: {
                Text("\(vm.playbackRate.formatted())×").font(.system(size: 12.5, weight: .semibold)).monospacedDigit().foregroundStyle(pal.text)
                    .frame(width: 42, height: 32).contentShape(Rectangle())
            }.buttonStyle(.plainHit).help("播放速度").accessibilityLabel("播放速度")
        }
        .padding(.leading, 8).padding(.trailing, 10).frame(height: 56)
        .frame(maxWidth: 580)
        .glass(pal, in: Capsule(style: .continuous))
    }
}

private struct Scrubber: View {
    var value: Double
    var total: Double
    var pal: Palette
    var onBegin: () -> Void
    var onChange: (Double) -> Void
    var onEnd: (Double) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let x = w * (total > 0 ? min(1, max(0, value / total)) : 0)
            ZStack(alignment: .leading) {
                Capsule().fill(pal.borderStrong).frame(height: 5)
                Capsule().fill(pal.accent).frame(width: x, height: 5)
                Capsule().fill(.white).frame(width: 22, height: 15).shadow(color: .black.opacity(0.28), radius: 2.5, y: 1)
                    .offset(x: min(max(x - 11, 0), w - 22))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if !dragging { dragging = true; onBegin() }
                    onChange(Double(min(max(g.location.x, 0), w) / w) * total)
                }
                .onEnded { g in dragging = false; onEnd(Double(min(max(g.location.x, 0), w) / w) * total) })
        }
        .accessibilityElement().accessibilityLabel("播放进度").accessibilityValue(mmss(value))
        .accessibilityAdjustableAction { d in onBegin(); onEnd(value + (d == .increment ? 15 : -15)) }
    }
}
