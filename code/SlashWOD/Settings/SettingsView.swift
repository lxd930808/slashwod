import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SlashWODCore
import SlashWODPersistence
import SlashWODUI

struct SettingsView: View {
    let services: CaptureServices
    @State private var failure: String?
    @State private var exporting = false
    @State private var importing = false
    @State private var backup: BackupDocument?
    @State private var pendingImport: Data?
    @State private var confirmImport = false
    @State private var importResult: ImportResultRoute?
    @State private var exportResult: ExportResultRoute?
    @State private var exportProgress = BackupExportProgress()
    @State private var importingMerge = false
    @State private var importFilename = "备份文件"
    @State private var diagnosticsFeedback: String?
    @ObservedObject private var model: SettingsCoordinator
    @ObservedObject private var cloud: CloudSyncCoordinator
    init(services: CaptureServices) {
        self.services = services
        _model = ObservedObject(wrappedValue: services.settings)
        _cloud = ObservedObject(wrappedValue: services.cloudSync)
    }

    var body: some View {
        ReviewPage {
            V3SectionTitle("健康")
            ReviewCard {
                NavigationLink("健康权限") { HealthPermissionHelpView() }
                if !services.health.pendingDeletions.isEmpty {
                    Divider()
                    NavigationLink {
                        HealthDeletionQueueView(services: services)
                    } label: {
                        AdaptiveRow {
                            Text("健康删除待处理")
                            Spacer(minLength: 4)
                            Text("\(services.health.pendingDeletions.count)")
                                .font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }
            V3SectionTitle("AI")
            if model.needsServiceConfirmation {
                ReviewNotice("AI 服务已变更，请重新确认各项授权")
            }
            ReviewCard {
                Toggle("启用 AI", isOn: Binding(get: { model.isEnabled }, set: { enabled in
                    perform { try model.setEnabled(enabled) }
                }))
                Text("暂停后不再发起新请求，已有建议保留。").font(.footnote).foregroundStyle(.secondary)
                Divider()
                ConsentChoiceLink(purpose: .courseParsing, model: model)
                ConsentChoiceLink(purpose: .whiteboardImageUpload, model: model)
                Divider()
                ConsentChoiceLink(purpose: .abilityParsing, model: model)
                Divider()
                ConsentChoiceLink(purpose: .abilityRecommendations, model: model)
                Divider()
                ConsentChoiceLink(purpose: .bodyInformation, model: model)
                Divider()
                ConsentChoiceLink(purpose: .recoveryWording, model: model)
                Divider()
                ConsentChoiceLink(purpose: .providerModelTraining, model: model)
                Divider()
                NavigationLink("AI 数据说明") { AIDataDisclosureView() }
                Divider()
                Button {
                    copyAIDiagnostics()
                } label: {
                    AdaptiveRow {
                        Text("复制最近 AI 诊断记录")
                        Spacer(minLength: 4)
                        let count = services.aiDiagnostics.recentEvents().count
                        if count > 0 {
                            Text("\(count) 条").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(DesignButtonStyle(primary: false))
                Text(diagnosticsFeedback ?? "仅含错误码、耗时与状态码，不含课表正文。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("每项单独授权，可随时撤回。").font(.footnote).foregroundStyle(.secondary)
            #if DEBUG
            DisclosureGroup("试用设置 · P-05 待产品裁决") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("单独关闭「能力用于推荐」后，在途建议如何处理尚未定稿。当前选择仅供试用，不是产品默认；不影响课表解析授权。").font(.footnote)
                    policyChoice(.discardInFlight, title: "丢弃在途结果（本次启动占位）")
                    policyChoice(.finishInFlight, title: "允许已发出的请求完成")
                    Text("此选择只作用于之后的撤回操作；每次启动仍使用显式试用占位，待产品裁决后定稿。").font(.footnote)
                }
            }
            #endif
            V3SectionTitle("重量单位")
            ReviewCard {
                Text("显示为")
                Picker("显示为", selection: Binding(get: { services.repository.snapshot().contents.displayPreferences.weightUnit }, set: { unit in
                    perform { try model.setWeightUnit(unit) }
                })) {
                    Text("kg").tag(WeightUnit.kg)
                    Text("lb").tag(WeightUnit.lb)
                }.pickerStyle(.segmented)
                Text("录入时未标单位的重量按此单位理解；切换只换算显示，不改原始记录。").font(.footnote)
            }
            V3SectionTitle("iCloud 与备份")
            ReviewCard {
                Toggle("iCloud 自动同步", isOn: Binding(get: { cloud.isEnabled }, set: services.setCloudSyncEnabled))
                Text("开启后，课表、训练成绩与能力历史自动同步到你的 iCloud 私有库。心率、热量、身体资料与个人建议保存在本机，可随本地备份导出。")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                cloudStatus
                if cloud.isEnabled {
                    Button("立即同步") { Task { await cloud.syncNow() } }
                        .buttonStyle(DesignButtonStyle(primary: false)).disabled(cloud.status == .syncing)
                }
                Divider()
                AdaptiveRow {
                    Button("导出备份") { beginExport() }.buttonStyle(DesignButtonStyle(primary: false)).disabled(exporting || importingMerge)
                    Button("导入备份") { failure = nil; importing = true }.buttonStyle(DesignButtonStyle(primary: false)).disabled(importingMerge || exporting)
                }
            }
            Text("备份文件未加密，请妥善保管。").font(.footnote).foregroundStyle(.secondary)
            if let notice = services.configurationNotice { ReviewNotice(notice) }
            if let failure { ReviewNotice(failure) }
        }
        .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .fileExporter(isPresented: $exporting, document: backup, contentTypes: [.json], defaultFilename: "SlashWOD-backup", onCompletion: { result in
            exportProgress.completed(result)
            switch exportProgress.state {
            case .saved(let url): exportResult = ExportResultRoute(url: url)
            case .failed: failure = "备份未能写出，请重试导出。"
            default: break
            }
            backup = nil
        }, onCancellation: { exportProgress.cancelled(); backup = nil })
        .navigationDestination(item: $importResult) { result in ImportResultView(result: result) }
        .navigationDestination(item: $exportResult) { result in ExportResultView(result: result) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let bytes = try Data(contentsOf: url)
                _ = try BackupService.decode(bytes)
                importFilename = url.lastPathComponent
                pendingImport = bytes; confirmImport = true
            } catch {
                pendingImport = nil
                if (error as NSError).code != NSUserCancelledError { failure = "未能读取有效备份，请检查文件及版本；本机资料未改变。" }
            }
        }
        .confirmationDialog("合并此备份？", isPresented: $confirmImport, titleVisibility: .visible) {
            Button("导入并合并") {
                guard !importingMerge, let bytes = pendingImport else { return }
                importingMerge = true
                do {
                    try model.importBackup(bytes)
                    importResult = ImportResultRoute(filename: importFilename, notices: model.importNotices ?? [])
                    failure = nil
                } catch { failure = "本次合并未完成，请重试；本机资料未改变。" }
                importingMerge = false
                pendingImport = nil
            }
            Button("取消", role: .cancel) { pendingImport = nil }
        } message: {
            Text("补入本机缺少的记录，冲突时保留本机数据。恢复的课表需要重新同步到 Watch。")
        }
    }
    @ViewBuilder private var cloudStatus: some View {
        let title: String = switch cloud.status {
        case .disabled: "自动同步已关闭"
        case .syncing: "正在同步 iCloud"
        case .synced(let date): "最近同步 · \(date.formatted(date: .abbreviated, time: .shortened))"
        case .queuedOffline(let count): count > 0 ? "离线待传 \(count) 项 · 联网后自动补传" : "等待网络 · 联网后自动同步"
        case .unavailable(let reason): reason
        }
        let icon: String = switch cloud.status {
        case .disabled: "icloud"
        case .syncing: "arrow.triangle.2.circlepath"
        case .synced: "checkmark.icloud"
        case .queuedOffline: "wifi.slash"
        case .unavailable: "exclamationmark.icloud"
        }
        Label(title, systemImage: icon).font(.subheadline)
        if case .unavailable = cloud.status, cloud.pendingCount > 0 {
            Text("本机已保存 · \(cloud.pendingCount) 项待传").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func copyAIDiagnostics() {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let version = [shortVersion, buildNumber.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        let count = services.aiDiagnostics.recentEvents().count
        let report = services.aiDiagnostics.formattedReport(
            appVersion: version.isEmpty ? nil : version,
            service: services.aiServiceID
        )
        UIPasteboard.general.string = report
        diagnosticsFeedback = count > 0
            ? "已复制最近 \(count) 条 AI 诊断记录，可直接粘贴发送。"
            : "已复制诊断摘要（当前暂无 AI 异常记录）。"
    }
    private func beginExport() {
        failure = nil; exportProgress.cancelled()
        do {
            backup = BackupDocument(data: try model.exportBackup())
            exportProgress.prepared(); exporting = true
        } catch { failure = "备份文件未能生成，请重试导出。" }
    }
    private func policyChoice(_ choice: AIRecommendationRevocationHandling, title: String) -> some View {
        Button { model.recommendationRevocation = choice } label: {
            Label(title, systemImage: model.recommendationRevocation == choice ? "checkmark.circle.fill" : "circle")
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(DesignButtonStyle(primary: false))
        .accessibilityValue(model.recommendationRevocation == choice ? "已选择，产品未定" : "未选择")
    }
    private func perform(_ action: () throws -> Void) {
        do { try action(); failure = nil }
        catch { failure = "操作未能保存，请重试；不会报告为已完成。" }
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
