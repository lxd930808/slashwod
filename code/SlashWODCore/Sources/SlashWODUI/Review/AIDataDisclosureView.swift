#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

/// 设置、单项授权与能力解析共用的完整数据告知。
public struct AIDataDisclosureView: View {
    public init() {}
    public var body: some View {
        ReviewPage {
            Text("阿里云百炼 · \(BailianLocalConfiguration.modelName())").font(.headline)
            if (try? WorkoutParseProvider.bundled()) == .jev {
                Text("课表文字同时发给 OpenRouter（Jev 分类）和百炼北京（关联动作）；公开动作目录仅发百炼。个人建议与能力解析仍用百炼。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("北京地域接入，不自动切换到境外服务").font(.footnote).foregroundStyle(.secondary)
            }
            ReviewCard {
                DesignSectionTitle("同意后会发送")
                disclosure("课表解析", detail: "选定课表识别出的文字，图片本身不上传")
                Divider()
                disclosure("能力文字解析", detail: "本次输入或选中的补记文字及公开动作目录。力量实际完成核对另附同一部分课表、默认重量单位，仅使用力量目录，不发送 WOD 或素质。")
                Divider()
                disclosure("个人建议", detail: "本次课表和相关动作的能力")
                Divider()
                disclosure("身体资料", detail: "已填写的出生年月、性别、身高、体重")
            }
            ReviewCard {
                DesignSectionTitle("不会发送")
                ForEach(["昵称", "心率", "活动热量", "完整训练历史", "未选中的照片"], id: \.self) { Text($0) }
            }
            ReviewCard {
                DesignSectionTitle("需要你知道")
                ReviewNotice("供应商对数据的留存范围、期限和删除方式尚未查明，App 不承诺保存天数。")
                ReviewNotice("关闭授权或暂停 AI，不会删除已经发送的数据。")
                ReviewNotice((try? WorkoutParseProvider.bundled()) == .jev
                    ? "Jev 为试验服务，尚未核查数据处理地域和供应商用途。"
                    : "按要求只在中国大陆处理和存储，实际链路仍在核实。")
            }
        }
        .navigationTitle("AI 数据说明")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        #endif
    }
    private func disclosure(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.bold())
            Text(detail).font(.subheadline)
        }
    }
}
#endif
