import SwiftUI
import AppKit
import ResoundCore

/// 右侧会议信息：上面是自动关联的日程，下面是用户写的补充说明。两者都会随会议交给 agent。
struct MeetingInspector: View {
    let rec: RecordingSummary
    @Environment(\.palette) private var pal
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            CalendarCard(rec: rec)
            Rectangle().fill(pal.border).frame(height: 1)
            NoteEditor().id(rec.id)   // a fresh editor per meeting: undo must not bring back another meeting's text
        }
        .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(alignment: .top) { TitlebarDragArea().frame(height: 26) }
    }
}

private struct CalendarCard: View {
    let rec: RecordingSummary
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("日历").font(.system(size: 14, weight: .bold)).foregroundStyle(pal.text)
                Spacer()
                if let c = vm.calendar {
                    Text(c.match == "manual" ? "手动选择" : "自动关联").font(.system(size: 12)).foregroundStyle(pal.text2)
                }
            }
            if let c = vm.calendar { event(c.event) }
            else if vm.loadingDetail { Text("正在载入…").font(.system(size: 13)).foregroundStyle(pal.text2) }
            else { empty }
        }
        .onChange(of: rec.id) { _, _ in showAll = false }
    }

    @ViewBuilder private func event(_ e: CalendarEvent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(e.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(pal.text).fixedSize(horizontal: false, vertical: true)
            Text(Self.span(e)).font(.system(size: 13)).monospacedDigit().foregroundStyle(pal.text2)
        }
        let names = e.attendees.map { $0.name.isEmpty ? $0.email : $0.name }.filter { !$0.isEmpty }
        if !names.isEmpty {
            HStack(spacing: 10) {
                HStack(spacing: -7) {
                    ForEach(Array(names.prefix(4).enumerated()), id: \.offset) { _, n in
                        SpeakerDot(name: n, anon: false, size: 26, pal: pal).overlay(Circle().strokeBorder(pal.bg, lineWidth: 1.5))
                    }
                }
                Text(names.count == 1 ? names[0] : "\(names[0])等 \(names.count) 人").font(.system(size: 13)).foregroundStyle(pal.text2).lineLimit(1)
            }
            .help(names.joined(separator: "、"))
            .accessibilityElement().accessibilityLabel("参会人：" + names.joined(separator: "、"))
        }
        if !e.description.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ScrollView {
                    Text(e.description).font(.system(size: 13)).lineSpacing(3).foregroundStyle(pal.text)
                        .lineLimit(showAll ? nil : 4).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDisabled(!showAll).frame(maxHeight: showAll ? 200 : nil).fixedSize(horizontal: false, vertical: true)
                if e.description.count > 80 || e.description.filter({ $0 == "\n" }).count > 3 {
                    Button(showAll ? "收起" : "显示全部") { showAll.toggle() }
                        .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(pal.accentText)
                }
            }
        }
        ForEach(e.links.prefix(4), id: \.self) { s in
            if let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
                Link(destination: u) {
                    Text(Self.label(u)).font(.system(size: 13)).foregroundStyle(pal.accentText).lineLimit(1).truncationMode(.middle)
                }.help(s)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        Text("没有关联的日程。").font(.system(size: 13)).foregroundStyle(pal.text2)
        if let choices = vm.calendarChoices, !choices.isEmpty {
            Menu("选择日程…") {
                ForEach(choices, id: \.id) { e in Button("\(e.title)（\(Self.span(e))）") { vm.linkCalendar(e) } }
            }
            .menuStyle(.button).fixedSize()
        } else {
            Button("查找日程…") { vm.loadCalendarChoices() }
                .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(pal.accentText)
        }
    }

    private static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日 HH:mm"; return f }()
    private static let hour: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static func span(_ e: CalendarEvent) -> String { "\(day.string(from: e.start))–\(hour.string(from: e.end))" }
    /// 链接只显示域名和最后一段，完整地址在悬停提示里。
    private static func label(_ u: URL) -> String {
        let last = u.pathComponents.last.flatMap { $0 == "/" ? nil : $0.removingPercentEncoding ?? $0 }
        return [u.host, last].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct NoteEditor: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("补充说明").font(.system(size: 14, weight: .bold)).foregroundStyle(pal.text)
                Spacer()
                Text(status).font(.system(size: 12)).foregroundStyle(vm.noteState == .failed ? pal.rec : pal.text2)
            }
            TextEditor(text: Binding(get: { vm.noteText }, set: { vm.editNote($0) }))
                .font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(pal.text)
                .scrollContentBackground(.hidden).scrollIndicators(.never)
                .padding(.horizontal, 9).padding(.vertical, 11)
                .overlay(alignment: .topLeading) {
                    if vm.noteText.isEmpty {
                        Text("写点转录里没有的背景，例如决定的原因、相关链接、要 agent 注意什么。")
                            .font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(pal.text2)
                            .padding(.horizontal, 14).padding(.vertical, 11).allowsHitTesting(false)
                    }
                }
                .background(pal.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(minHeight: 120, maxHeight: .infinity)
                .accessibilityLabel("补充说明")
            Text("agent 读取这场会议时，会同时拿到日历、补充说明、摘要和转录。")
                .font(.system(size: 12)).foregroundStyle(pal.text2).fixedSize(horizontal: false, vertical: true)
        }
        .onDisappear { vm.flushNote() }
    }

    private var status: String {
        switch vm.noteState { case .idle: return ""; case .saving: return "正在保存…"; case .saved: return "已保存"; case .failed: return "没存上" }
    }
}
