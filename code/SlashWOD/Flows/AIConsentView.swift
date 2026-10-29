import SwiftUI
import SlashWODCore
import SlashWODUI

extension AIConsentPurpose {
    var title: String {
        switch self {
        case .courseParsing: "用 AI 解析课表"
        case .abilityParsing: "用 AI 解析能力文字"
        case .abilityRecommendations: "用能力生成建议"
        case .bodyInformation: "用身体资料生成建议"
        case .providerModelTraining: "允许供应商用于模型训练"
        }
    }
    var settingsTitle: String {
        switch self {
        case .courseParsing: "课表解析"
        case .abilityParsing: "能力文字解析"
        case .providerModelTraining: "供应商模型训练"
        default: title
        }
    }
    var disclosure: String {
        switch self {
        case .courseParsing: "你选定课表识别出的文字。图片在本机识别，不上传。"
        case .abilityParsing: "本次输入或选中的文字，以及公开动作目录；不含已有档案和健康数据。"
        case .abilityRecommendations: "本次课表和相关动作的能力，不发送整份档案。"
        case .bodyInformation: "已填写的出生年月、性别、身高、体重；用到时会写进建议依据。"
        case .providerModelTraining: "供应商可以用你已同意发送的课表和能力来训练模型。"
        }
    }
    var alternative: String {
        switch self {
        case .courseParsing: "手动录入和修改课表。"
        case .abilityParsing: "在本机提取或手动填写。"
        case .abilityRecommendations: "不生成个人建议，照常按课表训练。"
        case .bodyInformation: "建议只参考动作能力。"
        case .providerModelTraining: "不会因此多发送任何内容。不同意不影响解析和建议。"
        }
    }
}

struct ConsentChoiceLink: View {
    let purpose: AIConsentPurpose
    @ObservedObject var model: SettingsCoordinator
    var body: some View {
        NavigationLink {
            AIConsentView(purpose: purpose, model: model)
        } label: {
            AdaptiveRow {
                Text(purpose.settingsTitle)
                Spacer(minLength: 4)
                Text(purpose.value(in: model.consent) ? "已同意" : "未同意")
                    .foregroundStyle(.secondary)
            }.frame(minHeight: 44)
        }
    }
}

struct AIConsentView: View {
    let purpose: AIConsentPurpose
    @ObservedObject var model: SettingsCoordinator
    var completed: ((Bool) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    var body: some View {
        ReviewPage {
            Text(purpose == .courseParsing && (try? WorkoutParseProvider.bundled()) == .jev
                 ? "OpenRouter · Jev + 百炼北京"
                 : purpose == .providerModelTraining ? "阿里云百炼" : "阿里云百炼 · \(BailianLocalConfiguration.modelName())").font(.headline)
            ReviewCard {
                Text(purpose == .providerModelTraining ? "用途" : "会发送").font(.headline)
                Text(purpose == .courseParsing && (try? WorkoutParseProvider.bundled()) == .jev
                     ? "课表文字同时发给两家服务：Jev 分类，百炼关联动作。公开动作目录仅发百炼，图片不上传。"
                     : purpose.disclosure)
            }
            ReviewCard {
                Text(purpose == .providerModelTraining ? "范围" : "不同意也可以").font(.headline)
                Text(purpose.alternative)
            }
            if purpose == .providerModelTraining {
                ReviewNotice("同意不代表供应商已经开始训练，用途控制仍在核实。")
            }
            ReviewNotice("留存期限尚未查明；撤回不会删除已发送的数据。")
            NavigationLink("AI 数据说明") { AIDataDisclosureView() }
            Text(purpose.value(in: model.consent) ? "当前：已同意" : "当前：未同意")
                .font(.footnote).foregroundStyle(.secondary)
            if let failure { ReviewNotice(failure) }
            Button("同意") { save(true) }
                .buttonStyle(DesignButtonStyle(primary: purpose != .providerModelTraining))
            Button("不同意") { save(false) }
                .buttonStyle(DesignButtonStyle(primary: purpose == .providerModelTraining))
        }
        .navigationTitle(purpose.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }
    private func save(_ value: Bool) {
        do {
            try model.setConsent(purpose, to: value)
            dismiss(); completed?(value)
        } catch { failure = "选择未能保存，请重试。" }
    }
}
