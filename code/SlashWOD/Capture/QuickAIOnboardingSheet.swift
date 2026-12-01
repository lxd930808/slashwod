import SlashWODCore
import SlashWODUI
import SwiftUI

struct QuickAIOnboardingSheet: View {
    @ObservedObject var settings: SettingsCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var allowProviderModelTraining = false
    @State private var allowImageUpload = false
    @State private var failure: String?

    var body: some View {
        ReviewPage {
            Label("一键开启智能训练助手", systemImage: "sparkles")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ReviewCard {
                Text("上传范围").font(.headline)
                Text("课表文字、你选择解析的能力文字，以及生成建议所需的相关动作能力会发给 DeepSeek。")
                Text("身体资料和恢复数据分别在设置里授权。").foregroundStyle(.secondary)
                Toggle("允许 DeepSeek 将发送内容用于模型训练", isOn: $allowProviderModelTraining)
                    .frame(minHeight: 44)
                Text("DeepSeek 可能使用 API 输入和输出改进模型。开启在线 AI 需要此授权。")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                Text("白板与离线功能").font(.headline)
                Text("白板可以在本机 OCR，配片、临场替换和准备状态调降可离线使用。")
                Toggle("允许上传白板原图做多模态直解", isOn: $allowImageUpload)
                    .frame(minHeight: 44)
                Text("默认关闭。开启后，DeepSeek可直接读取你选中的白板照片。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.font(.subheadline)
            if let failure { ReviewNotice(failure) }
            Button("同意并开启") {
                save {
                    try settings.enableQuickAI(whiteboardImageUpload: allowImageUpload,
                        providerModelTraining: allowProviderModelTraining)
                }
            }
            .buttonStyle(DesignButtonStyle())
            .disabled(!allowProviderModelTraining)
            Button("仅用本机离线版") { save { try settings.keepQuickAIOffline() } }
                .buttonStyle(DesignButtonStyle(primary: false))
        }
        .onAppear { allowProviderModelTraining = settings.consent.providerModelTraining }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }

    private func save(_ action: () throws -> Void) {
        do { try action(); dismiss() }
        catch { failure = "选择未能保存，请重试。" }
    }
}
