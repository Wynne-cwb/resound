import SwiftUI
import ResoundCore

// 侧栏：搜索 + 两级文件夹 + 录音列表 + 开始录音 / 设置。
//
// 性能约定（2026-12-25 实测后定）：
// - 文件夹头和录音行**拍平成一个列表**交给 LazyVStack，只建看得见的行。原来每个文件夹是一个 VStack，里面几十行一次全建。
// - 悬停状态放在每一行自己身上，鼠标划过只重算那一行。

struct LibrarySidebar: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    private enum Item: Identifiable {
        case header(LibraryModel.Section)
        case empty(LibraryModel.Section)
        case row(RecordingSummary, LibraryModel.Section)
        var id: String {
            switch self {
            case .header(let s): return "h-" + s.id
            case .empty(let s): return "e-" + s.id
            case .row(let r, _): return r.id
            }
        }
    }

    private func items() -> [Item] {
        vm.sections().flatMap { sec -> [Item] in
            if vm.isCollapsed(sec.id) { return [.header(sec)] }
            if sec.recordings.isEmpty { return vm.query.isEmpty && !sec.hasChildren ? [.header(sec), .empty(sec)] : [.header(sec)] }
            return [.header(sec)] + sec.recordings.map { .row($0, sec) }
        }
    }

    var body: some View {
        let _ = Perf.body("LibrarySidebar")
        VStack(spacing: 0) {
            HStack {
                Spacer()
                SidebarMenu()
            }
            .frame(height: 32).padding(.trailing, 8).padding(.bottom, 8)   // 和交通灯同一行
            .background(TitlebarDragArea())
            SearchField().padding(.horizontal, 12).padding(.bottom, 8)
            list
            if vm.selectionMode { MergeBar() } else { SidebarFooter() }
        }
    }

    private var list: some View {
        let items = items()
        let searching = !vm.query.isEmpty
        return ScrollView {
            LazyVStack(spacing: 2) {
                FinishingRow()
                ForEach(vm.pendingImports) { PendingRow(item: $0) }
                ForEach(items) { item in
                    switch item {
                    case .header(let s): FolderHeader(sec: s).dropTarget(s, vm)
                    case .empty(let s):
                        Text("还没有录音，可以拖进来").font(.system(size: 12)).foregroundStyle(pal.text2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, s.level == 0 ? 26 : 40).padding(.vertical, 7)
                            .dropTarget(s, vm)
                    case .row(let r, let s): RecordingRow(rec: r, level: s.level).dropTarget(s, vm)
                    }
                }
                if searching && !vm.selectionMode { ContentHits() }
                if searching, !vm.searchingContent, vm.contentHits.isEmpty || vm.selectionMode,
                   !items.contains(where: { if case .row = $0 { return true }; return false }) {
                    Text("没有找到「\(vm.query)」").font(.system(size: 12.5)).foregroundStyle(pal.text2).padding(.top, 20)
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 10)
        }
    }
}

private extension View {
    /// 把录音拖到文件夹的任何一行上都算放进这个文件夹。
    func dropTarget(_ sec: LibraryModel.Section, _ vm: LibraryModel) -> some View {
        dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            vm.move(id, to: sec.folderId); return true
        } isTargeted: { over in
            if over { vm.dragOverFolder = sec.id } else if vm.dragOverFolder == sec.id { vm.dragOverFolder = nil }
        }
    }
}

// MARK: - 顶部

private struct SidebarMenu: View {
    @Environment(LibraryModel.self) private var vm
    @EnvironmentObject private var app: AppModel
    @Environment(\.palette) private var pal
    var body: some View {
        Menu {
            Button("导入录音…") { vm.openImport() }
            Button("新建文件夹…") { vm.openNewFolder() }
            Button(vm.selectionMode ? "退出多选" : "选择并合并录音…") { vm.toggleSelectionMode() }
            Divider()
            Button(app.isDark ? "切换到浅色" : "切换到深色") { app.toggleTheme() }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(pal.text2)
                .frame(width: 32, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("导入、新建文件夹、合并录音").accessibilityLabel("更多操作")
    }
}

private struct SearchField: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    var body: some View {
        @Bindable var vm = vm
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(pal.text2)
            PlainField("搜索会议和转录", text: $vm.query)
                .font(.system(size: 13)).foregroundStyle(pal.text)
            if !vm.query.isEmpty {
                Button { vm.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(pal.text2)
                }.buttonStyle(.plainHit).accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12).frame(height: 32)
        .background(pal.fill, in: Capsule(style: .continuous))
    }
}

// MARK: - 文件夹

private struct FolderHeader: View {
    let sec: LibraryModel.Section
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    var body: some View {
        let open = !vm.isCollapsed(sec.id)
        let target = vm.dragOverFolder == sec.id && vm.dragRecId != nil
        Button { vm.toggleCollapse(sec.id) } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(pal.text2)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                Text(sec.name).font(.system(size: 12.5, weight: .bold)).foregroundStyle(pal.text).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(sec.total)").font(.system(size: 12)).monospacedDigit().foregroundStyle(pal.text2)
            }
            .padding(.leading, sec.level == 0 ? 8 : 22).padding(.trailing, 10)
            .frame(height: 30)
            .background(target ? pal.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        if let fid = sec.folderId {
            let org = vm.org
            let nested = org.folder(fid).flatMap { org.effectiveParent(of: $0) } != nil
            let targets = vm.parentChoices(for: fid)
            if !nested { Button("新建子文件夹…") { vm.openNewFolder(parentId: fid) } }
            if nested || !targets.isEmpty {
                Menu("移动文件夹到") {
                    if nested { Button("最外层") { vm.moveFolder(fid, to: nil) } }
                    if nested && !targets.isEmpty { Divider() }
                    ForEach(targets) { t in Button(t.name) { vm.moveFolder(fid, to: t.id) } }
                }
            }
            Divider()
            Button("重命名文件夹…") { vm.openRenameFolder(fid) }
            Button("删除文件夹…", role: .destructive) { vm.confirmDeleteFolderId = fid }
        }
    }
}

// MARK: - 录音行

private struct RecordingRow: View {
    let rec: RecordingSummary
    let level: Int
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    @State private var hover = false
    @State private var suggestOpen = false

    var body: some View {
        let _ = Perf.body("RecordingRow")
        let picking = vm.selectionMode
        let checked = picking && vm.mergeSelection.contains(rec.id)
        let on = picking ? checked : vm.selectedId == rec.id
        HStack(spacing: 9) {
            if picking {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16)).foregroundStyle(checked ? pal.accent : pal.text2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(rec.title).font(.system(size: 13.5, weight: on ? .semibold : .regular)).foregroundStyle(pal.text).lineLimit(1)
                Text("\(shortDate(rec.recordedAt)) · \(mmss(Double(rec.durationSec)))")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(pal.text2).lineLimit(1)
                status
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, level == 0 ? 25 : 39).padding(.trailing, 10).padding(.vertical, 7)
        .background(on ? pal.accentSoft : (hover ? pal.hover : .clear), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .opacity(vm.dragRecId == rec.id ? 0.4 : 1)
        .contentShape(Rectangle())
        .onTapGesture { if picking { vm.toggleMergeSelect(rec.id) } else { vm.select(rec.id) } }
        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .onHover { hover = $0 }
        .onDrag { if picking { return NSItemProvider() }; vm.dragRecId = rec.id; return NSItemProvider(object: rec.id as NSString) }
        .contextMenu { if !picking { RecordingActions(rec: rec) } }
    }

    @ViewBuilder private var status: some View {
        if vm.identifyingIds.contains(rec.id) { busy("识别说话人中…") }
        else if vm.summarizingIds.contains(rec.id) { busy("生成摘要中…") }
        else if !rec.identified { Text("还没识别说话人").font(.system(size: 11.5, weight: .medium)).foregroundStyle(pal.warn) }
        if vm.recomputingFolder.contains(rec.id) { busy("推算文件夹中…") }
        else if let s = vm.pendingFolderSuggestion(rec.id) {
            Button { suggestOpen = true } label: {
                Text("建议放进「\(vm.folderSuggestionLabel(s))」").font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(pal.accentText).lineLimit(1).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $suggestOpen, arrowEdge: .bottom) { suggestion(s) }
        }
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 5) {
            Spinner(size: 9, color: pal.accent)
            Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(pal.accentText).lineLimit(1)
        }
    }

    private func suggestion(_ s: FolderSuggestionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(vm.folderSuggestionIsNew(s) ? "新建「\(vm.folderSuggestionLabel(s))」并放进去？" : "放进「\(vm.folderSuggestionLabel(s))」？")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(pal.text)
            HStack(spacing: 8) {
                Button { vm.acceptFolderSuggestion(rec.id); suggestOpen = false } label: { PrimaryPill(pal: pal, title: "放进去", height: 28) }.buttonStyle(.plainHit)
                Button { vm.dismissFolderSuggestion(rec.id); suggestOpen = false } label: { SecondaryPill(pal: pal, title: "忽略", height: 28) }.buttonStyle(.plainHit)
            }
        }
        .padding(16).frame(width: 260, alignment: .leading)
    }
}

/// 一条录音能做的事：侧栏右键菜单和详情页「更多」共用。
struct RecordingActions: View {
    let rec: RecordingSummary
    @Environment(LibraryModel.self) private var vm
    var body: some View {
        Menu("移动到") {
            let org = vm.org
            ForEach(org.ordered()) { f in
                Button { vm.move(rec.id, to: f.id) } label: {
                    if vm.assign[rec.id] == f.id { Label(org.path(of: f), systemImage: "checkmark") } else { Text(org.path(of: f)) }
                }
            }
            if !vm.folders.isEmpty { Divider() }
            Button("未分类") { vm.move(rec.id, to: nil) }
            Divider()
            Button("新建文件夹…") { vm.openNewFolder(moveRec: rec.id) }
        }
        Button("重新推算文件夹") { vm.recomputeFolderSuggestion(rec.id) }.disabled(vm.recomputingFolder.contains(rec.id))
        Divider()
        Button("重命名…") { vm.openRenameRec(rec.id) }
        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([rec.audioURL]) }
        Divider()
        Button("删除…", role: .destructive) { vm.deleteRecId = rec.id }
    }
}

// MARK: - 转写中 / 收尾中

private struct FinishingRow: View {
    @EnvironmentObject private var rec: RecordingController
    @Environment(\.palette) private var pal
    var body: some View {
        if rec.isFinishing {
            HStack(spacing: 8) {
                Text("正在收尾新录音…").font(.system(size: 13, weight: .semibold)).foregroundStyle(pal.text)
                Spacer()
                Spinner(size: 13, color: pal.accent)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(pal.accentSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }
}

/// 后台待转写 / 转写中的占位行（导入的文件与刚录完的会议共用；失败可重试或移除）。
private struct PendingRow: View {
    let item: LibraryModel.ImportItem
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal

    private var failed: Bool { item.status == .failed }
    private var subtitle: String {
        switch item.status {
        case .failed: return item.error.map { "转写失败：\($0)" } ?? "转写失败"
        case .queued: return "排队等待转写…"
        case .identifying: return "识别说话人…"
        case .waitingNetwork: return "网络已断开，恢复后继续转写…"
        default: return "转写中…"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(pal.text).lineLimit(1)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(failed ? pal.rec : pal.text2).lineLimit(1).help(item.error ?? "")
            }
            Spacer(minLength: 0)
            if failed {
                action("arrow.clockwise", "重试转写") { vm.retryImport(item.id) }
                action("folder", "在 Finder 中显示音频") { vm.revealImport(item.id) }
                action("xmark", "从列表移除") { vm.dismissPending(item.id) }
            } else {
                Spinner(size: 13, color: pal.accent)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(failed ? pal.recSoft : pal.accentSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func action(_ icon: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(pal.text2).frame(width: 22, height: 24)
        }.buttonStyle(.plainHit).help(help).accessibilityLabel(help)
    }
}

// MARK: - 转录内容搜索结果

private struct ContentHits: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    var body: some View {
        if !vm.contentHits.isEmpty {
            HStack {
                Text("转录里提到").font(.system(size: 12.5, weight: .bold)).foregroundStyle(pal.text)
                Spacer(minLength: 4)
                Text("\(vm.contentHits.count)").font(.system(size: 12)).monospacedDigit().foregroundStyle(pal.text2)
            }
            .padding(.horizontal, 10).frame(height: 30).padding(.top, 8)
            ForEach(vm.contentHits) { ContentHitRow(hit: $0, query: vm.query) }
        }
    }
}

private struct ContentHitRow: View {
    let hit: LibraryModel.ContentHit
    let query: String
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    @State private var hover = false
    var body: some View {
        Button { vm.openContentHit(hit) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(hit.rec.title).font(.system(size: 13)).foregroundStyle(pal.text).lineLimit(1)
                highlightedTerms(hit.snippet, query: query, pal: pal)
                    .font(.system(size: 12)).foregroundStyle(pal.text2).lineLimit(3).multilineTextAlignment(.leading)
                Text([shortDate(hit.rec.recordedAt), mmss(hit.start), hit.speaker].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11.5)).foregroundStyle(pal.text2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(hover ? pal.hover : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

// MARK: - 底部

/// 开始 / 停止录音 + 设置。只有它订阅录音状态，每秒跳动的计时不会波及列表。
private struct SidebarFooter: View {
    @EnvironmentObject private var rec: RecordingController
    @EnvironmentObject private var settings: SettingsModel
    @Environment(\.palette) private var pal
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 8) {
            Button { rec.isRecording ? rec.stopAndIngest() : rec.startRecording() } label: {
                HStack(spacing: 8) {
                    if rec.isRecording {
                        RoundedRectangle(cornerRadius: 2.5).fill(.white).frame(width: 10, height: 10)
                        Text("停止录音").font(.system(size: 13.5, weight: .semibold))
                        Text(mmss(Double(rec.recSeconds))).font(.system(size: 13.5, weight: .semibold)).monospacedDigit()
                    } else if rec.isFinishing {
                        Spinner(size: 13, color: .white)
                        Text("收尾中…").font(.system(size: 13.5, weight: .semibold))
                    } else {
                        Circle().fill(.white).frame(width: 9, height: 9)
                        Text("开始录音").font(.system(size: 13.5, weight: .semibold))
                    }
                }
                .foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 38)
                .background(rec.isRecording ? pal.recFill : pal.accentFill, in: Capsule(style: .continuous))
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plainHit).disabled(rec.isFinishing)
            Button { openWindow(id: SettingsWindow.id) } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .medium)).foregroundStyle(pal.text)
                    .frame(width: 38, height: 38)
                    .background(pal.fill, in: Circle())
                    .overlay(alignment: .topTrailing) { if settings.needsAttention { Circle().fill(pal.accent).frame(width: 8, height: 8) } }
                    .contentShape(Circle())
            }
            .buttonStyle(.plainHit).help("设置").accessibilityLabel("设置")
        }
        .padding(10)
    }
}

/// 多选模式：已选几条 + 合并 / 取消。
private struct MergeBar: View {
    @Environment(LibraryModel.self) private var vm
    @Environment(\.palette) private var pal
    var body: some View {
        let n = vm.mergeSelection.count
        HStack(spacing: 8) {
            Button { vm.exitSelectionMode() } label: { SecondaryPill(pal: pal, title: "取消") }.buttonStyle(.plainHit)
            Text("已选 \(n) 条").font(.system(size: 12.5)).foregroundStyle(pal.text2).frame(maxWidth: .infinity)
            Button { vm.beginMerge() } label: { PrimaryPill(pal: pal, title: vm.merging ? "合并中…" : "合并") }
                .buttonStyle(.plainHit).disabled(n < 2 || vm.merging).opacity(n < 2 || vm.merging ? 0.5 : 1)
        }
        .padding(10)
    }
}
