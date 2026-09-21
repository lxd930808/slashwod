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
            Text("此文件无需密码，包含个人和训练资料，请自行保管。导出不会清理原设备的草稿或训练记录。")
            Button("完成") { dismiss() }.buttonStyle(CapturePrimaryButton())
        }.navigationTitle("备份已导出")
    }
}
