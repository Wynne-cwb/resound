import SwiftUI
import ResoundCore

/// 设置 › 摘要模板：列表。点一行编辑，右边可以设默认、删除。
struct TemplatesContent: View {
    @EnvironmentObject var settings: SettingsModel
    @Environment(\.palette) var pal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("摘要模板").font(.system(size: 24, weight: .bold)).foregroundStyle(pal.text)
                Spacer()
                Button { settings.openNewTemplate() } label: { PrimaryPill(pal: pal, title: "新增模板", height: 32) }.buttonStyle(.plainHit)
            }
            Text("不同类型的会议用不同的结构。日历和补充说明会自动加进去，不用在模板里写。")
                .font(.system(size: 13.5)).foregroundStyle(pal.text2).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 7)
            VStack(spacing: 0) {
                ForEach(settings.templates) { t in
                    row(t)
                    if t.id != settings.templates.last?.id { Rectangle().fill(pal.border).frame(height: 1).padding(.horizontal, 18) }
                }
            }
            .background(pal.elev, in: RoundedRectangle(cornerRadius: 16, style: .continuous)).stroke(pal.border, corner: 16)
            .padding(.top, 22)
        }
    }

    private func row(_ t: SummaryTemplate) -> some View {
        let isDefault = t.id == settings.defaultTplId
        return HStack(spacing: 12) {
            Button { settings.openEditTemplate(t.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(t.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(pal.text)
                        if isDefault { Text("默认").font(.system(size: 12, weight: .medium)).foregroundStyle(pal.accentText) }
                    }
                    Text(preview(t.prompt)).font(.system(size: 12.5)).foregroundStyle(pal.text2).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button("编辑…") { settings.openEditTemplate(t.id) }
                Button("设为默认") { settings.setDefaultTemplate(t.id) }.disabled(isDefault)
                Divider()
                Button("删除…", role: .destructive) { settings.confirmTplDeleteId = t.id }.disabled(!settings.canDeleteTemplate)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(pal.text2)
                    .frame(width: 30, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("\(t.name) 的更多操作")
        }
        .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 12)
    }

    private func preview(_ s: String) -> String { s.split(whereSeparator: \.isNewline).joined(separator: " ") }
}
