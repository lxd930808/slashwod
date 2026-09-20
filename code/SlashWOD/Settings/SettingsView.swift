import SwiftUI
import UniformTypeIdentifiers
import SlashWODCore
import SlashWODUI

struct SettingsView: View {
    let services: CaptureServices
    @State private var failure: String?
    @State private var exporting = false
    @State private var importing = false
    @State private var backup: BackupDocument?
    @State private var pendingImport: Data?
    @State private var confirmImport = false
    @ObservedObject private var model: SettingsCoordinator
    init(services: CaptureServices) {
        self.services = services
        _model = ObservedObject(wrappedValue: services.settings)
    }

    var body: some View {
        ReviewPage {
            Text("AI 数据处理").font(.headline)
            Text("四项授权分别生效；每次请求仍需满足对应用途的条件。").font(.footnote)
            ReviewCard {
                ConsentToggle(purpose: .courseParsing, model: model)
                Divider()
                ConsentToggle(purpose: .abilityRecommendations, model: model)
                Divider()
                ConsentToggle(purpose: .bodyInformation, model: model)
                Divider()
                ConsentToggle(purpose: .providerModelTraining, model: model)
            }
            if model.needsServiceConfirmation {
                ReviewNotice("尚未取得当前服务与发送范围的同意。请阅读下面的说明，再分别选择授权；旧服务的同意不会沿用。")
            }
            ServiceDisclosureView()
            ReviewCard {
                Text(model.isEnabled ? "AI 按各项授权使用" : "AI 新调用已暂停").font(.headline)
                Text("暂停不改变四项授权。旧建议与已有的「依据未更新」标识保留；暂停后的晚到结果不展示、不写回。").font(.footnote)
                Button(model.isEnabled ? "暂停 AI 新调用" : "恢复 AI 调用") {
                    perform { try model.setEnabled(!model.isEnabled) }
                }
                Text("恢复后仅在条件具备时为当前缺少建议的已确认待练课表补生成，不补历史、不上传草稿。").font(.footnote)
            }
            DisclosureGroup("试用设置 · P-05 待产品裁决") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("单独关闭「能力用于推荐」后，在途建议如何处理尚未定稿。当前选择仅供试用，不是产品默认；不影响课表解析授权。").font(.footnote)
                    policyChoice(.discardInFlight, title: "丢弃在途结果（本次启动占位）")
                    policyChoice(.finishInFlight, title: "允许已发出的请求完成")
                    Text("此选择只作用于之后的撤回操作；每次启动仍使用显式试用占位，待产品裁决后定稿。").font(.footnote)
                }
            }
            ReviewCard {
                Text("重量显示单位").font(.headline)
                Picker("重量显示单位", selection: Binding(get: { services.repository.snapshot().contents.displayPreferences.weightUnit }, set: { unit in
                    perform { try model.setWeightUnit(unit) }
                })) {
                    Text("kg").tag(WeightUnit.kg)
                    Text("lb").tag(WeightUnit.lb)
                }.pickerStyle(.segmented)
                Text("默认 kg。只换算显示，不改原始体重、能力或训练记录，不重新生成建议。").font(.footnote)
            }
            ReviewCard {
                Text("手动备份 · 无需密码").font(.headline)
                Text("包含已保存训练、曲线、能力、个人资料及已确认待练内容与建议；不含未确认草稿、临时图片或 AI 授权。文件无密码保护，请自行保管。不做自动云备份。").font(.footnote)
                Button("导出备份") { perform { backup = BackupDocument(data: try model.exportBackup()); exporting = true } }
                Button("导入备份并合并") { importing = true }
            }
            if let notices = model.importNotices {
                ReviewCard {
                    Text("本次导入结果").font(.headline)
                    ForEach(Array(notices.enumerated()), id: \.offset) { _, notice in Text(notice).font(.footnote).textSelection(.enabled) }
                }
            }
            if let notice = services.configurationNotice { ReviewNotice(notice) }
            if let failure { ReviewNotice(failure) }
        }
        .navigationTitle("设置")
        .fileExporter(isPresented: $exporting, document: backup, contentType: .json, defaultFilename: "SlashWOD-backup") { result in
            switch result {
            case .success: failure = "备份已导出。"
            case .failure: failure = "备份未能导出，请重试。"
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let bytes = try Data(contentsOf: url)
                _ = try BackupService.decode(bytes)
                pendingImport = bytes; confirmImport = true
            } catch { failure = "未能读取有效备份，请检查文件及版本；本机资料未改变。" }
        }
        .confirmationDialog("合并此备份？", isPresented: $confirmImport, titleVisibility: .visible) {
            Button("确认导入并合并") {
                if let bytes = pendingImport { perform { try model.importBackup(bytes) } }
                pendingImport = nil
            }
            Button("取消", role: .cancel) { pendingImport = nil }
        } message: {
            Text("补入缺少的记录，同记录冲突保留本机；已有待练内容、已使用或已删除项目按规则跳过并说明。恢复内容须重新同步 Watch，不补写健康。")
        }
    }
    private func policyChoice(_ choice: AIRecommendationRevocationHandling, title: String) -> some View {
        Button { model.recommendationRevocation = choice } label: {
            Label(title, systemImage: model.recommendationRevocation == choice ? "checkmark.circle.fill" : "circle")
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.bordered)
        .accessibilityValue(model.recommendationRevocation == choice ? "已选择，产品未定" : "未选择")
    }
    private func perform(_ action: () throws -> Void) {
        do { try action(); failure = nil }
        catch { failure = "操作未能保存，请重试；不会报告为已完成。" }
    }
}

struct ConsentToggle: View {
    let purpose: AIConsentPurpose
    @ObservedObject var model: SettingsCoordinator
    @State private var failure: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { purpose.value(in: model.consent) }, set: { value in
                do { try model.setConsent(purpose, to: value); failure = nil }
                catch { failure = "授权更改未能保存，请重试。" }
            })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.weight(.semibold))
                    Text(detail).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let failure { ReviewNotice(failure) }
        }
    }
    private var title: String {
        switch purpose {
        case .courseParsing: "使用 AI 解析课表"
        case .abilityRecommendations: "发送相关个人能力以生成建议"
        case .bodyInformation: "发送身体资料以生成建议"
        case .providerModelTraining: "允许供应商用于模型训练"
        }
    }
    private var detail: String {
        switch purpose {
        case .courseParsing: "仅解析你选中的课程内容；关闭不撤回其他用途授权"
        case .abilityRecommendations: "发送本次课表及相关动作能力；关闭后不发起新的推荐请求"
        case .bodyInformation: "出生年月、性别、身高、体重；关闭后新的建议请求不附带这些资料"
        case .providerModelTraining: "单独授权模型训练用途，不扩大发送范围；关闭仍可使用不训练的解析与建议服务"
        }
    }
}

struct ServiceDisclosureView: View {
    var body: some View {
        ReviewCard {
            Text("服务与发送范围").font(.headline)
            Text("已选服务：阿里云百炼，模型 qwen3.8-flash。当前接入采用北京 API 地址，不自动切换境外服务。")
            Text("解析仅发送所选课程内容；当前实现先在设备识别图片文字，再发送识别文字与候选，不上传图片文件。推荐发送已确认的本次课表与相关当前动作能力；身体资料仅在单独同意后附带，留空字段不发送。")
            Text("不会发送昵称、心率曲线、活动热量、完整训练历史，以及未选中的相册内容。模型训练同意不扩大上述发送范围；当前 API 接入按不用于训练的服务方式调用，打开此项不代表已启动供应商训练。")
            ReviewNotice("产品要求输入与结果仅在中国大陆处理和存储，但实际处理链路、供应商用途控制与配置尚待完整核查，不能仅凭北京地址认定已满足。")
            ReviewNotice("供应商对正文、图片、缓存及备份的留存范围、具体期限和删除方式尚未查明。首轮内部试用暂缓这项核查，扩大分发前必须核实并更新说明。当前不承诺任何保存天数或处理后即删除。")
            Text("关闭授权、暂停 AI 或清理本机图片，都不代表供应商已停止处理或删除此前发送的数据。资料在本机保存、不做自动云备份，与获得同意后向 AI 发送数据是两件事。")
        }.font(.footnote)
    }
}

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
