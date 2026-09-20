import SwiftUI
import SlashWODCore
import SlashWODUI

struct ProfileInfoView: View {
    let services: CaptureServices
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PersonalProfileDraft?
    @State private var failure: String?
    var body: some View {
        ReviewPage {
            Text("全部可留空。出生年月、性别、身高、体重获单独授权后可参与建议，用到时写进建议依据；留空表示未知，不会被推测。").font(.footnote)
            if draft != nil {
                ReviewCard {
                    field("昵称", text: binding(\.nickname))
                    Divider()
                    field("出生年月", text: binding(\.birthMonth))
                    Text("仅填写到月份，格式：年-月；留空为未填写。").font(.caption)
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("性别").font(.callout)
                        Picker("性别", selection: Binding(get: { draft?.sex }, set: { draft?.sex = $0 })) {
                            Text("不填（未填写）").tag(Optional<KnownSex>.none)
                            Text("男").tag(Optional(KnownSex.male))
                            Text("女").tag(Optional(KnownSex.female))
                        }.labelsHidden()
                    }
                    Divider()
                    field("身高（cm）", text: binding(\.height), numeric: true)
                    Divider()
                    field("体重（\(draft!.weightUnit.rawValue)）", text: binding(\.bodyWeight), numeric: true)
                    if let original = draft?.original.bodyWeight {
                        Text("已保存原始体重：\(ReviewText.decimal(original.value)) \(original.unit.rawValue)").font(.caption)
                        if original.unit != draft?.weightUnit { Text("上方体重为换算显示；未编辑时保留原值。").font(.caption) }
                    }
                }
            }
            Text("体重显示随重量单位偏好换算。只有编辑体重并完成保存才记录新数值及当前输入单位。").font(.footnote)
            ReviewCard {
                ConsentToggle(purpose: .bodyInformation, model: services.settings)
                Text("这是一项独立授权，即时保存。关闭仍可使用另已授权的课表解析与基于动作能力的建议；不会发送心率、热量或完整历史。").font(.footnote)
                NavigationLink("查看完整服务与发送范围") { ReviewPage { ServiceDisclosureView() }.navigationTitle("AI 数据说明") }
            }
            Text("资料保存在本机，随手动备份导出；无需注册登录，不做自动云备份。身体资料只有在单独同意后才会随建议请求发送给外部 AI。").font(.footnote)
            if let failure { ReviewNotice(failure) }
        }
        .navigationTitle("个人资料")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    do {
                        guard let draft else { return }
                        try services.settings.saveProfile(draft.confirmed(), expecting: draft.original)
                        dismiss()
                    } catch let error as ProfileInputError { failure = error.localizedDescription }
                    catch { failure = "资料未能保存，或已在别处更改，请重新核对后重试。" }
                }.disabled(draft == nil)
            }
        }
        .onAppear {
            guard draft == nil else { return }
            do {
                let data = services.repository.snapshot().contents
                draft = try PersonalProfileDraft(profile: data.personalProfile, preferences: data.displayPreferences)
            } catch { failure = "资料未能显示，请检查原始体重是否可换算。" }
        }
    }
    private func binding(_ key: WritableKeyPath<PersonalProfileDraft, String>) -> Binding<String> {
        Binding(get: { draft?[keyPath: key] ?? "" }, set: { draft?[keyPath: key] = $0 })
    }
    private func field(_ title: String, text: Binding<String>, numeric: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout)
            TextField("未填写", text: text)
                .keyboardType(numeric ? .decimalPad : .default)
                .textFieldStyle(.roundedBorder).accessibilityLabel(title)
        }
    }
}
