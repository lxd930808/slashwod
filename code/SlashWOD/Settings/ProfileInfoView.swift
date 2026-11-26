import SwiftUI
import SlashWODCore
import SlashWODUI

struct ProfileInfoView: View {
    let services: CaptureServices
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PersonalProfileDraft?
    @State private var failure: String?
    @State private var choosingBirthMonth = false
    var body: some View {
        ReviewPage {
            if draft != nil {
                ReviewCard {
                    field("昵称", text: binding(\.nickname))
                    Divider()
                    Button { choosingBirthMonth = true } label: {
                        AdaptiveRow {
                            Text("出生年月")
                            Spacer()
                            Text(birthMonthLabel)
                            Image(systemName: "chevron.right")
                        }.frame(minHeight: 44)
                    }
                    Divider()
                    AdaptiveRow {
                        Text("性别").font(.callout)
                        Picker("性别", selection: Binding(get: { draft?.sex }, set: { draft?.sex = $0 })) {
                            Text("不填").tag(Optional<KnownSex>.none)
                            Text("男").tag(Optional(KnownSex.male))
                            Text("女").tag(Optional(KnownSex.female))
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                    Divider()
                    field("身高（cm）", text: binding(\.height), numeric: true)
                    Divider()
                    field("体重（\(draft!.weightUnit.rawValue)）", text: binding(\.bodyWeight), numeric: true)
                    if let original = draft?.original.bodyWeight, original.unit != draft?.weightUnit {
                        Text("原始记录 \(ReviewText.decimal(original.value)) \(original.unit.rawValue)").font(.caption)
                    }
                }
            }
            ReviewCard {
                Text("心率负荷 · 最大心率").font(.headline)
                field("手动值（bpm）", text: binding(\.manualMaximumHeartRate), numeric: true)
                Text("手动值优先，清空后恢复自动取值。参考值用于心率负荷估算，也随新课表同步到配对的 Apple Watch，用于实练心率分区。历史训练保留当时使用的参考值。").font(.footnote)
                if let profile = try? draft?.confirmed(),
                   let reference = HeartRateLoad.maximum(profile: profile,
                        records: services.repository.snapshot().contents.trainings, at: Date(), calendar: .current) {
                    Text("当前生效：\(reference.value.value.formatted(.number.precision(.fractionLength(0...1)))) bpm · \(reference.source.label)")
                        .font(.subheadline)
                } else {
                    Text("请补全出生年月或手动填写最大心率。").font(.footnote)
                }
            }
            .id("maximum-heart-rate-settings")
            Text("全部可留空；留空的项目不会被推测。").font(.footnote)
            Text("AI 建议").font(.headline)
            ReviewCard {
                ConsentChoiceLink(purpose: .bodyInformation, model: services.settings)
                Text("同意后，已填写的出生年月、性别、身高、体重会随建议请求发送。").font(.footnote)
            }
            Text("昵称、出生年月、性别、身高和体重由这台 iPhone 保存。").font(.footnote)
            if let failure { ReviewNotice(failure) }
        }
        .navigationTitle("个人资料")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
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
        .sheet(isPresented: $choosingBirthMonth) {
            BirthMonthPickerView(initial: BirthMonthSelection(draftText: draft?.birthMonth ?? "").value) { draft?.birthMonth = $0 }
        }
        .onAppear {
            guard draft == nil else { return }
            do {
                let data = services.repository.snapshot().contents
                draft = try PersonalProfileDraft(profile: data.personalProfile, preferences: data.displayPreferences)
            } catch { failure = "资料未能显示，请检查原始体重是否可换算。" }
        }
    }
    private var birthMonthLabel: String {
        guard let value = BirthMonthSelection(draftText: draft?.birthMonth ?? "").value else { return "未填写" }
        return "\(value.year) 年 \(value.month) 月"
    }
    private func binding(_ key: WritableKeyPath<PersonalProfileDraft, String>) -> Binding<String> {
        Binding(get: { draft?[keyPath: key] ?? "" }, set: { draft?[keyPath: key] = $0 })
    }
    private func field(_ title: String, text: Binding<String>, numeric: Bool = false) -> some View {
        AdaptiveRow {
            Text(title).font(.callout).frame(minWidth: 80, alignment: .leading)
            Spacer(minLength: 0)
            TextField("未填写", text: text)
                .keyboardType(numeric ? .decimalPad : .default)
                .multilineTextAlignment(.trailing).fontWeight(.semibold).frame(minHeight: 44).accessibilityLabel(title)
        }
    }
}
