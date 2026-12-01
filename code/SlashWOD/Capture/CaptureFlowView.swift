import AVFoundation
import PhotosUI
import SlashWODCore
import SlashWODUI
import SwiftUI

struct CaptureFlowView: View {
    @ObservedObject var model: CaptureCoordinator
    @ObservedObject var parseController: CaptureParseController
    let route: CaptureRoute
    @ObservedObject var settings: SettingsCoordinator
    let calendar: Calendar
    let weightUnit: WeightUnit
    let catalog: MovementCatalog
    @State private var consentPurpose: AIConsentPurpose?
    @State private var consentContinuation: ConsentContinuation?
    @State private var cameraExplanation = false
    @State private var cameraReady = false
    private enum ConsentContinuation { case parse, localParse, confirm }
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var photos: [PhotosPickerItem] = []
    @State private var camera = false
    @State private var discard = false
    @State private var existing = false
    @State private var message: String?
    @State private var importing = false
    @State private var preview: ImagePreview?
    @State private var pastedText = ""
    @State private var refineCourse = false
    private var showingProgress: Bool { parseController.showingProgress && !existing }
    private var progress: ParsingProgress {
        #if DEBUG && targetEnvironment(simulator)
        if CaptureServices.visualAuditScenario == "parsing", !parseController.showingProgress {
            return ParsingProgress(imageCount: model.draft?.images.references.count ?? 0)
        }
        #endif
        return parseController.progress
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let message { notice(message) }
                    if let warning = model.cleanupWarning {
                        notice(warning)
                        Button("重试清理") { model.retryCleanup() }
                    }
                    if existing { capture } else if showingProgress { parsing } else {
                        switch model.screen {
                        case .capture: capture
                        case .parsing: parsing
                        case .review:
                            if model.review?.parseFallback != nil, model.draft?.images.references.isEmpty == false,
                               settings.isEnabled && settings.consent.courseParsing {
                                Button("用白板图片重新解析") { refineCourse = true }.frame(minHeight: 44)
                            }
                            CaptureReviewView(model: model, report: { message = $0 }, weightUnit: weightUnit, catalog: catalog,
                                canUseAI: settings.isEnabled && settings.consent.courseParsing)
                        case .completed: completed
                        }
                    }
                }
                .padding(20)
            }
            .background(color(.background))
            .foregroundStyle(color(.textPrimary))
            .safeAreaInset(edge: .bottom) { bottom }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.screen == .completed ? "完成" : "取消") {
                        parseController.cancel()
                        dismiss()
                    }
                }
                if model.screen == .review && !showingProgress && !existing {
                    ToolbarItem(placement: .secondaryAction) {
                        Button("查看本次图片") { model.showCapture() }
                    }
                }
            }
        }
        .tint(color(.accent))
        .interactiveDismissDisabled(importing)
        .onAppear {
            existing = route.hasExistingDraft
            if route.camera && !existing { openCamera() }
            #if DEBUG && targetEnvironment(simulator)
            if CaptureServices.visualAuditScenario == "parsing" {
                existing = false
                model.showRecognitionProgress()
            }
            #endif
        }
        .onChange(of: photos) { _, value in
            guard !value.isEmpty else { return }
            importing = true
            let version = model.draft?.version
            Task { @MainActor in
                defer { importing = false; photos = [] }
                do {
                    var data: [Data] = []
                    for item in value {
                        guard let bytes = try await item.loadTransferable(type: Data.self), UIImage(data: bytes) != nil else {
                            throw AIGatewayFailure.invalidInput
                        }
                        data.append(bytes)
                    }
                    guard version == model.draft?.version else { message = "草稿已变化，请重新选择图片。"; return }
                    parseController.cancel()
                    try model.addImages(data)
                } catch { report(error) }
            }
        }
        .sheet(item: $consentPurpose, onDismiss: continueAfterConsent) { purpose in
            NavigationStack {
                AIConsentView(purpose: purpose, model: settings) { allowed in
                    if purpose == .courseParsing {
                        consentContinuation = allowed ? .parse : .localParse
                    } else { consentContinuation = .confirm }
                }
            }
        }
        .sheet(isPresented: $cameraExplanation, onDismiss: {
            if cameraReady { cameraReady = false; camera = true }
        }) { CameraPermissionView { cameraReady = true } }
        .sheet(isPresented: $camera) {
            CameraPicker { data in
                guard let data else { message = "未取得照片，请重试或从相册选择。"; return }
                perform { parseController.cancel(); try model.addImages([data]) }
            }
        }
        .sheet(item: $preview) { value in
            NavigationStack {
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: value.image).resizable().scaledToFit().frame(maxWidth: 1000)
                }
                .navigationTitle("本次图片")
                .toolbar { Button("完成") { preview = nil } }
            }
        }
        .confirmationDialog("重新解析白板图片？", isPresented: $refineCourse, titleVisibility: .visible) {
            Button("重新解析") { startParsing() }
            Button("取消", role: .cancel) {}
        } message: { Text("识别成功后会更新当前核对内容。") }
        .confirmationDialog("明确放弃这份草稿？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃并重新录入", role: .destructive) {
                perform {
                    parseController.cancel()
                    try model.abandon()
                    try model.begin(on: today(), editing: route.editing, supplementing: route.supplementing,
                        scheduledDay: route.scheduledDay)
                    if route.manual { useManualEntry() }
                    existing = false
                }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("将清理草稿图片副本，保留原待练课表与相册原图。") }
    }
    private var title: String {
        if showingProgress || existing || (model.screen == .capture && model.review?.supplementing == true) {
            return model.review?.supplementing == true ? "补拍补充" : "录入训练"
        }
        return switch model.screen {
        case .capture: "录入训练"
        case .parsing: "录入训练"
        case .review: "核对训练内容"
        case .completed: "已确认训练内容"
        }
    }
    private var capture: some View {
        VStack(alignment: .leading, spacing: 14) {
            if existing {
                VStack(alignment: .leading, spacing: 8) {
                    Label("已有一份未确认的草稿", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text("继续上次的草稿，或明确放弃后重新录入。首版同时只保留一份草稿。")
                        .font(.subheadline)
                    AdaptiveRow {
                        Button("继续草稿") {
                            perform {
                                if !parseController.showingProgress { try model.resume() }
                                existing = false
                            }
                        }
                        Button("放弃并重新录入") { discard = true }
                    }.buttonStyle(AccessibleButtonStyle(bordered: true)).frame(minHeight: 44)
                }.padding(14).background(color(.attention).opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
            }
            AdaptiveRow {
                Text("本次图片").font(.headline)
                Spacer()
                Text("\(model.draft?.images.references.count ?? 0) / 5").monospacedDigit()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 2 : 3), spacing: 10) {
                ForEach(model.draft?.images.references ?? [], id: \.self) { id in
                    imageTile(id)
                }
                RoundedRectangle(cornerRadius: 14)
                    .fill(color(.unknown).opacity(0.08))
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "plus").font(.title3)
                            Text(full ? "已达上限" : "添加图片").font(.caption).multilineTextAlignment(.center)
                        }.padding(6).foregroundStyle(color(.textSecondary))
                    }
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(color(.unknown).opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [4])) }
            }
            Text("单次最多 5 张，拍照与相册合并计算。移除一张后可再添加，不会静默丢弃。")
                .font(.footnote).foregroundStyle(color(.textSecondary))
            AdaptiveRow {
                Button { openCamera() } label: { Label("拍照", systemImage: "camera").frame(maxWidth: .infinity, minHeight: 44) }
                PhotosPicker(selection: $photos, maxSelectionCount: max(1, 5 - (model.draft?.images.references.count ?? 0)),
                             matching: .images) {
                    Label("从相册选择", systemImage: "photo").frame(maxWidth: .infinity, minHeight: 44)
                }
            }.buttonStyle(AccessibleButtonStyle(bordered: true)).disabled(full || importing || existing)
            if importing { ProgressView("正在保存所选图片") }
            ReviewCard {
                Label("粘贴微信群课表", systemImage: "doc.on.clipboard").font(.headline)
                PasteButton(payloadType: String.self) {
                    if let first = $0.first { pastedText = first; parseText() }
                }.frame(minHeight: 44)
                DisclosureGroup("填写或修改课表文字") {
                    TextEditor(text: $pastedText).frame(minHeight: 100).accessibilityLabel("课表文字")
                    Button("解析课表", action: parseText).frame(minHeight: 44)
                        .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.disabled(importing || existing)
            Button("手动填写训练内容") { useManualEntry() }
                .frame(minHeight: 44).disabled(importing || existing)
            if model.review?.reviewed == true {
                Button("返回核对内容") { useManualEntry() }.frame(minHeight: 44).disabled(existing)
            }
        }
    }
    private func imageTile(_ id: ImageID) -> some View {
        ZStack(alignment: .topTrailing) {
            if let bytes = try? model.image(id), let image = UIImage(data: bytes) {
                Button { preview = ImagePreview(image: image) } label: {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(height: 145).frame(maxWidth: .infinity).clipped()
                }
                .accessibilityLabel("查看本次图片")
            } else { NoDataLabel().frame(height: 145) }
            Button { perform { parseController.cancel(); try model.removeImage(id) } } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44)
                    .background(color(.card).opacity(0.85), in: Circle())
            }.accessibilityLabel("移除这张图片").disabled(importing || existing)
        }.clipShape(RoundedRectangle(cornerRadius: 14))
    }
    private var parsing: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles").font(.system(size: 42))
                .foregroundStyle(color(.accent)).frame(width: 96, height: 96)
                .background(color(.accent).opacity(0.08), in: RoundedRectangle(cornerRadius: 32))
            Text(progress.isComplete ? "解析完成" : progress.hasFailure ? "解析未完成"
                : progress.imageCount == 0 ? "正在拆分课表文字" : "正在解析 \(progress.imageCount) 张图片")
                .font(.title3.bold())
            Text(progress.isComplete ? "即将进入核对" : progress.canReuseRecognition ? "已识别的文字仍保留" : "完成后可以核对修改")
                .foregroundStyle(color(.textSecondary)).multilineTextAlignment(.center)
            if parseController.usingVision {
                ProgressView("DeepSeek 视觉模型正在读取白板")
            } else if progress.imageCount == 0 {
                if let failure = model.failure { notice(failure) }
                else { ProgressView("正在整理课表阶段") }
            } else {
                parsingSteps
            }
            if !progress.isComplete && progress.imageCount > 0 {
                Label(parseController.usingVision ? "按原图授权将白板照片发给DeepSeek" : "在本机识别白板文字", systemImage: "lock")
                    .font(.footnote).foregroundStyle(color(.textSecondary))
            }
            if parseController.isParsing {
                Text("可锁屏或切换应用，解析完成后自动保存在草稿中")
                    .font(.footnote).foregroundStyle(color(.textSecondary))
                Button("收起页面，后台继续解析") { dismiss() }.frame(minHeight: 44)
            }
            if progress.hasFailure && progress.imageCount > 0 {
                Button("重试") { startParsing() }.buttonStyle(CapturePrimaryButton())
            }
            if !progress.isComplete {
                Button("改为手动填写") { useManualEntry() }
                    .frame(maxWidth: .infinity, minHeight: 50).background(color(.card), in: RoundedRectangle(cornerRadius: 16))
            }
        }.padding(.top, 30)
    }
    private var parsingSteps: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ReviewCard {
                ForEach(ParsingProgress.Step.allCases, id: \.self) { step in
                    HStack(alignment: .top, spacing: 12) {
                        progressIcon(progress.state(step)).frame(width: 24)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(step.title)
                                .foregroundStyle(color(progress.state(step) == .waiting ? .textSecondary : .textPrimary))
                            if let detail = progress.detail(step, at: context.date) {
                                Text(detail).font(.footnote)
                                    .foregroundStyle(color(progress.hasFailure && progress.state(step) != .completed && progress.state(step) != .waiting ? .attention : .textSecondary))
                            }
                            if step == .recognition, progress.state(step) == .running {
                                ProgressView(value: Double(progress.recognizedCount), total: Double(max(1, progress.imageCount)))
                                    .progressViewStyle(.linear)
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(progress.accessibilityLabel(step, at: context.date))
                }
            }
        }
    }
    @ViewBuilder private func progressIcon(_ state: ParsingProgress.State) -> some View {
        switch state {
        case .waiting: Image(systemName: "circle").foregroundStyle(color(.textSecondary))
        case .running: ProgressView()
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(color(.confirmed))
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(color(.attention))
        }
    }
    @ViewBuilder private var completed: some View {
        Text("课表已保存")
        if let plan = model.confirmedPlan {
            if model.pendingPlan?.id != plan.id, let day = plan.scheduledDay {
                Text("已加入 \(ReviewText.day(day)) 排期。")
            } else {
                watchSyncSummary(plan)
            }
        }
        if let failure = model.failure {
            notice(failure)
            Button("重试保存状态") { model.refreshConfirmedEffects() }
        }
    }
    @ViewBuilder private func watchSyncSummary(_ plan: ConfirmedPlan) -> some View {
        switch plan.watchSync {
        case .acknowledged:
            Text("课表内容已同步到 Watch")
            RecommendationSyncView(model: model)
        case .backgroundPending:
            StatusBadge(state: .unconfirmed)
            Text("已发出，打开手表即可查看")
        case .failed:
            StatusBadge(state: .failure)
            Text("Watch 尚未收到本版课表，不能开始训练。")
            Button("重新同步") { perform { try model.retrySync() } }
        default:
            StatusBadge(state: .unconfirmed)
            Text("尚未收到 Watch 的同步确认。")
            Button("重新同步") { perform { try model.retrySync() } }
        }
    }
    private var willQueue: Bool {
        guard let day = model.draft?.scheduledDay else { return false }
        return day != (try? today())
    }
    @ViewBuilder private var bottom: some View {
        if !existing { VStack(spacing: 8) {
            if model.screen == .capture && !showingProgress {
                Button("开始解析（\(model.draft?.images.references.count ?? 0) 张）") { startParsing() }
                    .buttonStyle(CapturePrimaryButton()).disabled(importing || existing || model.draft?.images.references.isEmpty != false)
            } else if model.screen == .review && !showingProgress {
                Button(willQueue ? "确认并加入排期" : "确认并同步到 Watch") { confirmWithExplanation() }
                    .buttonStyle(CapturePrimaryButton()).disabled(!model.canConfirm)
                Text(willQueue ? "确认后保存排期，设为今日待练时同步到 Watch。" : model.review?.supplementing == true
                     ? "确认后更新当前待练课表，并按已同意范围生成个人建议。"
                     : "确认后替换当前待练内容，并按已同意范围生成个人建议。")
                    .font(.caption).foregroundStyle(color(.textSecondary)).multilineTextAlignment(.center)
            }
        }.padding(20).background(color(.background)) }
    }
    private var full: Bool { (model.draft?.images.references.count ?? 0) >= 5 }
    private func color(_ token: SlashWODColor) -> Color { token.color(for: scheme) }
    private func notice(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(color(.attention)).padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color(.attention).opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }
    private func perform(_ action: () throws -> Void) {
        do { try action(); message = nil } catch { report(error) }
    }
    private func report(_ error: any Error) {
        switch error {
        case CaptureError.imageLimit: message = "已达 5 张上限，请移除或替换已有图片；原有图片保持不变。"
        case CaptureError.pendingPlanChanged: message = "待练课表已变化或已开练，原草稿保留，请返回核对当前状态。"
        default: message = "操作未能保存，原有内容仍保留，请重试。"
        }
    }
    private func parseText() {
        perform {
            try parseController.startTextParsing(pastedText,
                useAI: settings.isEnabled && settings.consent.courseParsing)
        }
    }
    private func startParsing() {
        if settings.isEnabled && settings.needsExplanation(.courseParsing) && !settings.consent.courseParsing {
            consentPurpose = .courseParsing
            return
        }
        parseController.startParsing(localOnly: !settings.isEnabled || !settings.consent.courseParsing, fallbackToLocal: true)
    }
    private func useManualEntry() {
        parseController.cancel()
        model.useManualEntry()
        existing = false
    }
    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { message = "此设备无法使用相机，可从相册选择或手动填写。"; return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { camera = true }
        else { cameraExplanation = true }
    }
    private func confirmWithExplanation() {
        if !willQueue && settings.isEnabled && settings.needsExplanation(.abilityRecommendations) {
            consentPurpose = .abilityRecommendations
        } else { perform { _ = try model.confirm(today: today()) } }
    }
    private func continueAfterConsent() {
        let action = consentContinuation; consentContinuation = nil
        switch action {
        case .parse: startParsing()
        case .localParse: parseController.startParsing(localOnly: true)
        case .confirm: confirmWithExplanation()
        case nil: break
        }
    }
    private func today() throws -> CalendarDay {
        try todayCalendarDay(Date(), calendar: calendar)
    }
}
private struct ImagePreview: Identifiable {
    let id = UUID()
    let image: UIImage
}
struct CapturePrimaryButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(SlashWODColor.card.color(for: scheme))
            .background(SlashWODColor.accent.color(for: scheme).opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4),
                        in: RoundedRectangle(cornerRadius: 17))
    }
}
