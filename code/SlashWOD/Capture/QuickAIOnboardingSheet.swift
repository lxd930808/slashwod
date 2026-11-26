import SlashWODCore
import SlashWODUI
import SwiftUI

struct QuickAIOnboardingSheet: View {
    @ObservedObject var settings: SettingsCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var allowImageUpload = false
    @State private var failure: String?

    var body: some View {
        ReviewPage {
            Label("一键开启智能训练助手", systemImage: "sparkles")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ReviewCard {
                Text("上传范围").font(.headline)
                Text("课表文字、你选择解析的能力文字，以及生成建议所需的相关动作能力会发给阿里云百炼。")
                if settings.sendsCourseTextToJev {
                    Text("课表文字也会发给 OpenRouter（Jev）做分类。")
                }
                Text("身体资料、恢复数据和供应商模型训练分别在设置里授权。")
                    .foregroundStyle(.secondary)
                Divider()
                Text("白板与离线功能").font(.headline)
                Text("白板可以在本机 OCR，配片、临场替换和准备状态调降可离线使用。")
                Toggle("允许上传白板原图做多模态直解", isOn: $allowImageUpload)
                    .frame(minHeight: 44)
                Text("默认关闭。开启后，阿里云百炼可直接读取你选中的白板照片。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.font(.subheadline)
            if let failure { ReviewNotice(failure) }
            Button("同意并开启") { save { try settings.enableQuickAI(whiteboardImageUpload: allowImageUpload) } }
                .buttonStyle(DesignButtonStyle())
            Button("仅用本机离线版") { save { try settings.keepQuickAIOffline() } }
                .buttonStyle(DesignButtonStyle(primary: false))
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }

    private func save(_ action: () throws -> Void) {
        do { try action(); dismiss() }
        catch { failure = "选择未能保存，请重试。" }
    }
}
