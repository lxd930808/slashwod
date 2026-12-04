#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

/// 设置、单项授权与能力解析共用的完整数据告知。
public struct AIDataDisclosureView: View {
    public init() {}
    public var body: some View {
        ReviewPage {
            Text("DeepSeek · \(DeepSeekLocalConfiguration.modelName())").font(.headline)
            ReviewCard {
                DesignSectionTitle("同意后会发送")
                disclosure("课表解析", detail: "选定的课表文字。另行同意上传白板图片后，选中的照片会压缩发送。")
                Divider()
                disclosure("能力文字解析", detail: "本次输入或选中的补记文字及公开动作目录。力量实际完成核对另附同一部分课表、默认重量单位，仅使用力量目录，不发送 WOD 或素质。")
                Divider()
                disclosure("个人建议", detail: "本次课表和相关动作的能力")
                Divider()
                disclosure("身体资料", detail: "已填写的出生年月、性别、身高、体重")
                Divider()
                disclosure("准备状态文案", detail: "近 7 天 HRV、静息心率和睡眠时长的均值、基线偏离度和本机计算的档位。")
            }
            ReviewCard {
                DesignSectionTitle("不会发送")
                ForEach(["昵称", "原始心率与睡眠样本", "活动热量", "完整训练历史", "未选中的照片"], id: \.self) { Text($0) }
            }
            ReviewCard {
                DesignSectionTitle("需要你知道")
                if AIProxyConfiguration.isConfigured() {
                    ReviewNotice("请求经由 SlashWOD 安全代理转发至 DeepSeek。代理仅用于 Apple 设备校验、限流与转发，不留存你的课表、图片或能力正文。")
                }
                ReviewNotice("DeepSeek 可能使用 API 输入和输出训练和改进模型。在线 AI 仅在你单独同意供应商模型训练后发送已授权的内容。")
                ReviewNotice("关闭授权或暂停 AI，不会删除已经发送的数据。")
                Link("DeepSeek 开放平台隐私政策",
                    destination: URL(string: "https://cdn.deepseek.com/policies/zh-CN/deepseek-open-platform-privacy-policy.html")!)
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
