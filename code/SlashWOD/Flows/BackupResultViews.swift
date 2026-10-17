import SwiftUI
import SlashWODUI

struct ImportResultRoute: Hashable {
    let id = UUID()
    let filename: String
    let notices: [String]
}
struct ImportResultView: View {
    let result: ImportResultRoute
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ReviewPage {
            Text(result.filename).font(.headline)
            ForEach(Array(result.notices.prefix(2).enumerated()), id: \.offset) { _, text in
                ReviewCard { Text(text).font(.headline) }
            }
            Text("本次明细").font(.headline)
            ForEach(Array(result.notices.dropFirst(2).enumerated()), id: \.offset) { _, text in
                ReviewCard { Text(text).textSelection(.enabled) }
            }
            Button("完成") { dismiss() }.buttonStyle(CapturePrimaryButton())
        }.navigationTitle("导入已完成")
    }
}
struct ExportResultRoute: Hashable {
    let id = UUID()
    let url: URL
}
struct ExportResultView: View {
    let result: ExportResultRoute
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ReviewPage {
            ReviewCard {
                Text("文件已成功写出").font(.headline)
                Text(result.url.lastPathComponent).textSelection(.enabled)
                Text("保存位置：\(result.url.deletingLastPathComponent().path)").font(.footnote).textSelection(.enabled)
            }
            ReviewCard {
                Text("备份包含").font(.headline)
                Text("已保存的训练记录与心率曲线（含阶段、暂停和缺失信息）")
                Text("能力档案与个人资料")
                Text("已确认的待练课表与已有建议")
                Text("不含未确认草稿、临时图片或 AI 授权。").font(.footnote).foregroundStyle(.secondary)
            }
            Text("备份文件未加密，请妥善保管。").font(.footnote)
            Button("完成") { dismiss() }.buttonStyle(CapturePrimaryButton())
        }.navigationTitle("备份已导出")
    }
}
