import AVFoundation
import PhotosUI
import SlashWODCore
import SlashWODUI
import SwiftUI

struct CaptureFlowView: View {
    @ObservedObject var model: CaptureCoordinator
    let hasExistingDraft: Bool
    @ObservedObject var settings: SettingsCoordinator
    let weightUnit: WeightUnit
    @State private var consentPurpose: AIConsentPurpose?
    @State private var consentContinuation: ConsentContinuation?
    @State private var cameraExplanation = false
    @State private var cameraReady = false
    private enum ConsentContinuation { case parse, confirm }
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var photos: [PhotosPickerItem] = []
    @State private var camera = false
    @State private var discard = false
    @State private var existing = false
    @State private var message: String?
    @State private var importing = false
    @State private var recognition: Task<Void, Never>?
    @State private var preview: ImagePreview?
    private let recognizer = CaptureTextRecognition()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let message { notice(message) }
                    if let warning = model.cleanupWarning {
                        notice(warning)
                        Button("重试清理") { model.retryCleanup() }
                    }
                    switch model.screen {
                    case .capture: capture
                    case .parsing: parsing
                    case .review: CaptureReviewView(model: model, report: { message = $0 }, weightUnit: weightUnit)
                    case .completed: completed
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
                        stopRecognition(); model.cancel(); dismiss()
                    }
                }
                if model.screen == .review {
                    ToolbarItem(placement: .secondaryAction) {
                        Button("查看本次图片") { model.showCapture() }
                    }
                }
            }
        }
        .tint(color(.accent))
        .interactiveDismissDisabled(importing)
        .onAppear {
            existing = hasExistingDraft
            #if DEBUG && targetEnvironment(simulator)
            if CaptureServices.visualAuditScenario == "parsing" { existing = false; model.showRecognitionProgress() }
            #endif
        }
        .onDisappear { stopRecognition(); model.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { stopRecognition(); model.cancel() }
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
                    try model.addImages(data)
                } catch { report(error) }
            }
        }
        .sheet(item: $consentPurpose, onDismiss: continueAfterConsent) { purpose in
            NavigationStack {
                AIConsentView(purpose: purpose, model: settings) { allowed in
                    if purpose == .courseParsing {
                        if allowed { consentContinuation = .parse } else { model.useManualEntry() }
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
                perform { try model.addImages([data]) }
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
        .confirmationDialog("明确放弃这份草稿？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃并重新录入", role: .destructive) {
                perform { try model.abandon(); try model.begin(on: today()); existing = false }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("将清理草稿图片副本，保留原待练课表与相册原图。") }
    }
    private var title: String {
        switch model.screen {
        case .capture: "录入训练"
        case .parsing: "解析中"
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
                        Button("继续草稿") { perform { try model.resume(); existing = false } }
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
            Button("手动填写训练内容") { model.useManualEntry(); existing = false }
                .frame(minHeight: 44).disabled(importing || (existing && model.review == nil))
            if model.review?.reviewed == true {
                Button("返回核对内容") { model.useManualEntry() }.frame(minHeight: 44)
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
            Button { perform { try model.removeImage(id) } } label: {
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
            Text(model.failure == nil ? "正在解析 \(model.draft?.images.references.count ?? 0) 张图片" : "解析未完成")
                .font(.title3.bold())
            Text("解析结果会先显示为可编辑的待核对内容，确认后才成为正式待练课表。")
                .foregroundStyle(color(.textSecondary)).multilineTextAlignment(.center)
            if let failure = model.failure {
                StatusBadge(state: .failure)
                Text(failure)
                Button("重试解析") { startParsing() }.buttonStyle(AccessibleButtonStyle(bordered: true))
            } else { ProgressView().accessibilityLabel("解析中，尚未完成") }
            VStack(alignment: .leading, spacing: 20) {
                Label("识别本次图片中的文字", systemImage: "text.viewfinder")
                Label("按三个分类整理，保留冲突候选", systemImage: "square.stack")
                Label("生成可编辑的待核对结果", systemImage: "square.and.pencil")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                .background(color(.card), in: RoundedRectangle(cornerRadius: 18))
            Label("图片在设备上识别，仅在已同意时发送本次课程文字。心率、热量与完整训练历史不会发送给外部 AI。", systemImage: "lock")
                .font(.footnote).foregroundStyle(color(.textSecondary))
            Button("改为手动填写") { stopRecognition(); model.useManualEntry() }
                .frame(maxWidth: .infinity, minHeight: 50).background(color(.card), in: RoundedRectangle(cornerRadius: 16))
        }.padding(.top, 30)
    }
    @ViewBuilder private var completed: some View {
        Text("已保存确认后的文字课表。原图副本不进入历史附件。")
        if let plan = model.confirmedPlan {
            switch plan.watchSync {
            case .acknowledged:
                Text("课表内容已同步到 Watch")
                RecommendationSyncView(model: model)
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
        if let failure = model.failure {
            notice(failure)
            Button("重试保存状态") { model.refreshConfirmedEffects() }
        }
    }
    @ViewBuilder private var bottom: some View {
        VStack(spacing: 8) {
            if model.screen == .capture {
                Button("开始解析（\(model.draft?.images.references.count ?? 0) 张）") { startParsing() }
                    .buttonStyle(CapturePrimaryButton()).disabled(importing || existing || model.draft?.images.references.isEmpty != false)
            } else if model.screen == .review {
                Button("确认并同步到 Watch") { confirmWithExplanation() }
                    .buttonStyle(CapturePrimaryButton()).disabled(!model.canConfirm)
                Text("确认后替换当前待练内容，并按已同意范围生成个人建议。")
                    .font(.caption).foregroundStyle(color(.textSecondary)).multilineTextAlignment(.center)
            }
        }.padding(20).background(color(.background))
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
    private func startParsing() {
        if !settings.consent.courseParsing { consentPurpose = .courseParsing; return }
        stopRecognition()
        guard let draft = model.draft else { return }
        model.showRecognitionProgress()
        recognition = Task { @MainActor in
            do {
                let images = try draft.images.references.map { ($0, try model.image($0)) }
                let sources = try await recognizer.recognize(images)
                guard !Task.isCancelled, model.draft?.version == draft.version, model.screen == .parsing else { return }
                try model.parse(sources: sources)
            } catch {
                if !Task.isCancelled { model.reportRecognitionFailure() }
            }
        }
    }
    private func stopRecognition() { recognition?.cancel(); recognition = nil }
    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { message = "此设备无法使用相机，可从相册选择或手动填写。"; return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { camera = true }
        else { cameraExplanation = true }
    }
    private func confirmWithExplanation() {
        if settings.needsExplanation(.abilityRecommendations) {
            consentPurpose = .abilityRecommendations
        } else { perform { _ = try model.confirm() } }
    }
    private func continueAfterConsent() {
        let action = consentContinuation; consentContinuation = nil
        switch action {
        case .parse: startParsing()
        case .confirm: confirmWithExplanation()
        case nil: break
        }
    }
    private func today() throws -> CalendarDay {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return try CalendarDay(year: c.year!, month: c.month!, day: c.day!)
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
