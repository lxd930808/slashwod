import SlashWODUI
import SwiftUI

struct TodayPasteSheet: View {
    let onReview: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            ReviewPage {
                Text("从微信复制课表，粘贴后即可拆分训练阶段。").font(.subheadline)
                PasteButton(payloadType: String.self) {
                    if let first = $0.first { text = first; review() }
                }
                    .frame(minHeight: 44)
                TextEditor(text: $text).frame(minHeight: 160)
                    .accessibilityLabel("课表文字")
                if let failure { ReviewNotice(failure) }
                Button("解析课表", action: review).buttonStyle(DesignButtonStyle()).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .navigationTitle("粘微信课表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func review() {
        do { try onReview(text) }
        catch { failure = "未能导入。请检查课表文字，或先继续处理已有草稿。" }
    }
}
