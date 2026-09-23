import SwiftUI
import SlashWODCore
import SlashWODUI

extension AIConsentPurpose {
    var title: String {
        switch self {
        case .courseParsing: "使用 AI 解析课表"
        case .abilityParsing: "使用 AI 解析能力文字"
        case .abilityRecommendations: "发送相关个人能力以生成建议"
        case .bodyInformation: "发送身体资料以生成建议"
        case .providerModelTraining: "允许供应商用于模型训练"
        }
    }
    var disclosure: String {
        switch self {
        case .courseParsing: "仅发送你选定课表的文字与识别候选。当前试用由设备先识别图片文字，暂不发送图片文件。不同意也可手动录入与修改课表。"
        case .abilityParsing: AbilityParseRequest.disclosure
        case .abilityRecommendations: "发送当前课表及本次建议所需的相关能力，不发送整份能力档案。不同意将不生成或刷新个人建议；另已同意的课表解析仍可使用。"
        case .bodyInformation: "仅包括已填写的出生年月、性别、身高、体重，用到时会写进建议依据。留空表示未知，不推测。此项同意本身不会授权发送个人能力。不同意仍可使用另已同意的课表解析与基于动作能力的建议。"
        case .providerModelTraining: "仅针对另已获准发送的课程内容及相关个人能力，不因打开此项增加发送内容。不同意不妨碍通过符合不训练要求的服务使用另已同意的解析与建议。打开此项不代表供应商已开始训练，也不代表用途控制已经核实。"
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
            VStack(alignment: .leading, spacing: 6) {
                Text(purpose.title)
                Text(purpose.value(in: model.consent) ? "已同意 · 查看说明并选择" : "未同意 · 查看说明并选择").font(.caption)
            }.frame(minHeight: 44)
        }
    }
}

struct AIConsentView: View {
    let purpose: AIConsentPurpose
    @ObservedObject var model: SettingsCoordinator
    var completed: ((Bool) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var choice = false
    @State private var loadedChoice = false
    @State private var failure: String?
    var body: some View {
        ReviewPage {
            Text("阿里云百炼 · \(BailianLocalConfiguration.modelName())").font(.headline)
            ReviewCard {
                Text("这项用途会发送什么").font(.headline)
                Text(purpose.disclosure)
            }
            ReviewNotice("供应商留存范围、具体期限和删除方式尚未查明；首轮内部试用暂缓核查。")
            NavigationLink("查看服务与完整数据说明") {
                ReviewPage { ServiceDisclosureView() }.navigationTitle("服务与数据说明")
            }
            ReviewCard { Toggle(purpose.title, isOn: $choice) }
            Text("只保存本页选择，不改变其他用途的同意。无建议也可按已同步课表训练。").font(.footnote)
            if let failure { ReviewNotice(failure) }
            Button("完成选择") { save(choice) }.buttonStyle(CapturePrimaryButton())
            Button("暂不使用此用途") { save(false) }
        }
        .navigationTitle(purpose.title)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        .onAppear {
            guard !loadedChoice else { return }
            choice = purpose.value(in: model.consent); loadedChoice = true
        }
    }
    private func save(_ value: Bool) {
        do {
            try model.setConsent(purpose, to: value)
            dismiss(); completed?(value)
        } catch { failure = "选择未能保存，请重试。" }
    }
}
