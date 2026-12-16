import AVFoundation
import PhotosUI
import SlashWODCore
import SlashWODUI
import SwiftUI

struct CaptureFlowView: View {
    @ObservedObject var model: CaptureCoordinator
    @ObservedObject var parseController: CaptureParseController
    @ObservedObject var settings: SettingsCoordinator
    let calendar: Calendar
    var locked = false
    var fixedDay: CalendarDay? = nil
    var saveLabel = "保存课表"
    var publicationFields: AnyView? = nil
    var publish: ((TrainingContent) async throws -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var mode: ImportMode?
    @State private var consentMode: ImportMode?
    @State private var allowProviderModelTraining = false
    @State private var showingDate = false
    @State private var camera = false
    @State private var cameraExplanation = false
    @State private var cameraReady = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var saving = false
    @State private var pastedText = ""
    @State private var message: String?
    @State private var discard = false
    @State private var discardPastedText = false
    @State private var preview: ImagePreview?

    private enum ImportMode { case photo, text }
    private var remaining: Int { SelectedImages.maxCount - (model.draft?.images.references.count ?? 0) }
    private var busy: Bool { importing || saving || parseController.isParsing }
    private var targetDay: CalendarDay? { fixedDay ?? model.draft.map { $0.scheduledDay ?? $0.enteredOn } }
    private var localNotice: String? { message ?? model.failure }

    var body: some View {
        NavigationStack {
            ReviewPage {
                if let localNotice { ReviewNotice(localNotice) }
                if locked { ReviewNotice("已正式开练 · 课表计划已锁定。复盘可记录实际成绩。") }
                if let publicationFields { publicationFields.disabled(busy) }
                if mode == .photo {
                    photoImport
                } else {
                    editor
                }
                if parseController.isParsing {
                    ProgressView(parseController.usingVision ? "正在识别图片" : "正在解析课表")
                }
            }
            .navigationTitle(mode == .photo ? "自动识别课表" : (publish == nil ? "录入课表" : "编排馆课"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: close) {
                        Label(mode == .photo ? "返回" : "取消", systemImage: mode == .photo ? "chevron.left" : "xmark")
                    }.labelStyle(.iconOnly).buttonStyle(V3CircleHeaderButton()).disabled(importing || saving)
                }
                ToolbarItem(placement: .primaryAction) {
                    if fixedDay == nil {
                        Button { showingDate = true } label: {
                            Label(dateLabel, systemImage: "calendar").font(.subheadline.bold())
                        }.labelStyle(.titleAndIcon).tint(SlashWODColor.accent.color(for: scheme))
                            .disabled(busy || locked || mode == .photo)
                            .accessibilityLabel("排期日期，" + dateLabel)
                            .popover(isPresented: $showingDate) {
                                DatePicker("排期日期", selection: date, in: calendar.startOfDay(for: .now)..., displayedComponents: .date)
                                    .datePickerStyle(.graphical).padding().frame(minWidth: 290, idealWidth: 315)
                                    .presentationCompactAdaptation(.popover)
                            }
                    }
                }
                if publish == nil, mode != .photo, model.draft != nil, !locked {
                    ToolbarItem(placement: .secondaryAction) {
                        Button("放弃草稿", role: .destructive) { discard = true }.disabled(busy)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    if mode == .photo {
                        Button("解析并追加分段") { requestParse(.photo) }
                            .buttonStyle(DesignButtonStyle()).disabled(remaining == SelectedImages.maxCount || busy || locked)
                    } else {
                        Button(model.review?.editing == true && dateLabel != "今天" ? "另存未来排期" : saveLabel, action: save)
                            .buttonStyle(DesignButtonStyle()).disabled(!model.canConfirm || busy || locked)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 8).background(.bar)
            }
        }
        .interactiveDismissDisabled()
        .onAppear {
            if model.draft != nil && !parseController.isParsing { perform { try model.resume() }; model.useManualEntry() }
            if parseController.isParsing && model.draft?.images.references.isEmpty == false { mode = .photo }
        }
        .onChange(of: parseController.showingProgress) { _, showing in
            if !showing && model.screen == .review {
                if mode == .text { pastedText = "" }
                if mode == .photo { perform { try model.finishImageBatch() } }
                mode = nil
            }
        }
        .onChange(of: parseController.isParsing) { _, parsing in
            if !parsing && parseController.showingProgress && model.screen != .review {
                message = ParsingProgress.Step.allCases.compactMap { step in
                    if case .failed(let reason) = parseController.progress.state(step) { return reason }
                    return nil
                }.first ?? "未能识别目标日期的课表，可重试或手动添加分段。"
            }
        }
        .onChange(of: settings.isEnabled) { _, enabled in
            if !enabled { parseController.cancel() }
        }
        .onChange(of: settings.consent) { old, new in
            if old.courseParsing && !new.courseParsing || old.whiteboardImageUpload && !new.whiteboardImageUpload
                || old.providerModelTraining && !new.providerModelTraining { parseController.cancel() }
        }
        .onChange(of: locked) { _, locked in
            if locked { parseController.cancel(); mode = nil }
        }
        .onChange(of: photos) { _, selection in
            guard !selection.isEmpty else { return }
            importPhotos(selection)
        }
        .confirmationDialog("放弃当前草稿？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃草稿", role: .destructive) { perform { try model.abandon(); dismiss() } }
        }
        .confirmationDialog("粘贴的文字尚未加入课表", isPresented: $discardPastedText, titleVisibility: .visible) {
            Button("丢弃这段文字并退出", role: .destructive) { closeEditor() }
            Button("继续编辑", role: .cancel) {}
        }
        .sheet(isPresented: Binding(get: { consentMode != nil }, set: { if !$0 { consentMode = nil } })) {
            if let consentMode {
                consent(consentMode)
            }
        }
        .sheet(isPresented: $cameraExplanation, onDismiss: {
            if cameraReady { cameraReady = false; camera = true }
        }) { CameraPermissionView { cameraReady = true } }
        .sheet(isPresented: $camera) {
            CameraPicker { data in
                if let data, !locked { perform { try model.addImages([data]) } }
                else { message = "未取得照片，可重试或从相册选择。" }
            }
        }
        .sheet(item: $preview) { value in
            NavigationStack {
                ScrollView { Image(uiImage: value.image).resizable().scaledToFit() }
                    .navigationTitle("课表图片")
                    .toolbar { Button("完成") { preview = nil } }
            }
        }
    }

    private var editor: some View {
        Group {
            ReviewCard {
                CaptureHeading("自动识别并填入分段")
                if let targetDay {
                    Text("多日课表仅提取 \(ReviewText.day(targetDay)) 的内容").font(.footnote).foregroundStyle(.secondary)
                }
                AdaptiveRow {
                    Button { mode = .photo; message = nil } label: { Label("拍照 / 选图", systemImage: "camera") }
                    Button { mode = mode == .text ? nil : .text } label: { Label("粘贴文字", systemImage: "doc.on.clipboard") }
                }.buttonStyle(DesignButtonStyle(primary: false))
                if mode == .text {
                    PasteButton(payloadType: String.self) { if let first = $0.first { pastedText = first } }
                    TextEditor(text: $pastedText).frame(minHeight: 100).scrollContentBackground(.hidden)
                        .padding(8).background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityLabel("课表文字")
                    Button("解析并追加分段") { requestParse(.text) }.buttonStyle(DesignButtonStyle(primary: false))
                        .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.disabled(busy || locked)
            CaptureReviewView(model: model, report: { message = $0 },
                canUseAI: publish == nil && settings.isEnabled && settings.consent.courseParsing)
                .disabled(busy || locked)
        }
    }

    private var photoImport: some View {
        ReviewCard {
            AdaptiveRow {
                CaptureHeading("白板照片 / PPT 页面")
                Spacer()
                Text("\(SelectedImages.maxCount - remaining) / \(SelectedImages.maxCount)")
                    .font(.headline.monospacedDigit()).foregroundStyle(SlashWODColor.accent.color(for: scheme))
            }
            if let targetDay { Text("仅提取 \(ReviewText.day(targetDay)) 的课表").font(.footnote).foregroundStyle(.secondary) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                ForEach(model.draft?.images.references ?? [], id: \.self, content: imageTile)
            }
            AdaptiveRow {
                Button(action: openCamera) { Label("继续拍照", systemImage: "camera") }
                PhotosPicker(selection: $photos, maxSelectionCount: max(1, remaining), selectionBehavior: .ordered, matching: .images) {
                    Label("相册多选", systemImage: "photo")
                }
            }.buttonStyle(DesignButtonStyle(primary: false)).disabled(remaining <= 0 || locked)
            Text("识别结果会追加到分段末尾。").font(.footnote).foregroundStyle(.secondary)
        }.disabled(busy)
    }

    private func imageTile(_ id: ImageID) -> some View {
        ZStack(alignment: .topTrailing) {
            if let bytes = try? model.image(id), let image = UIImage(data: bytes) {
                Button { preview = ImagePreview(image: image) } label: {
                    Image(uiImage: image).resizable().scaledToFill().frame(height: 116).frame(maxWidth: .infinity).clipped()
                }.buttonStyle(.plain).accessibilityLabel("查看图片")
            }
            Button(role: .destructive) { perform { try model.removeImage(id) } } label: {
                Image(systemName: "xmark.circle.fill").font(.title3).frame(width: 44, height: 44)
                    .background(SlashWODColor.card.color(for: scheme).opacity(0.85), in: Circle())
            }.buttonStyle(.plain).accessibilityLabel("移除此页").disabled(locked)
        }.clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var dateLabel: String {
        if calendar.isDateInToday(date.wrappedValue) { return "今天" }
        return date.wrappedValue.formatted(.dateTime.month().day())
    }

    private var date: Binding<Date> {
        Binding {
            guard let targetDay else { return .now }
            return calendar.date(from: DateComponents(year: targetDay.year, month: targetDay.month, day: targetDay.day)) ?? .now
        } set: { date in
            perform {
                try model.setScheduledDay(CalendarDay(date: date, calendar: calendar), today: todayCalendarDay(.now, calendar: calendar))
                showingDate = false
            }
        }
    }

    private func close() {
        parseController.cancel()
        if mode == .photo {
            model.useManualEntry()
            mode = nil
            message = nil
        } else if !pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            discardPastedText = true
        } else {
            closeEditor()
        }
    }

    private func closeEditor() {
        perform {
            if publish == nil { try model.discardDraftIfEmpty() }
            dismiss()
        }
    }

    private func save() {
        guard !locked else { return }
        if let publish, let content = model.draft?.content {
            saving = true
            Task {
                defer { saving = false }
                do {
                    try await publish(content)
                    try? model.abandon()
                    dismiss()
                }
                catch { message = "发布未完成。\(error.localizedDescription)" }
            }
        } else {
            perform { try model.confirm(today: todayCalendarDay(.now, calendar: calendar)); dismiss() }
        }
    }

    private func requestParse(_ mode: ImportMode) {
        let needed: Set<AIConsentPurpose> = mode == .photo ? [.courseParsing, .whiteboardImageUpload, .providerModelTraining] : [.courseParsing, .providerModelTraining]
        let declined = needed.contains { !settings.needsExplanation($0) && !$0.value(in: settings.consent) }
        if settings.isEnabled, !declined, needed.contains(where: { settings.needsExplanation($0) }) {
            consentMode = mode
        } else {
            parse(mode, online: settings.isEnabled && needed.allSatisfy { $0.value(in: settings.consent) })
        }
    }

    private func consent(_ mode: ImportMode) -> some View {
        NavigationStack {
            ReviewPage {
                Text(mode == .photo ? "将选中的课表图片发送给 AI 识别分段。" : "将目标日期的课表文字发送给 AI 识别分段。")
                if !settings.consent.providerModelTraining {
                    Toggle("允许 DeepSeek 将发送内容用于模型训练", isOn: $allowProviderModelTraining)
                        .frame(minHeight: 44)
                    Text(AIConsentPurpose.providerModelTraining.disclosure).font(.footnote).foregroundStyle(.secondary)
                }
                Text("你也可以在本机完成识别。之后可在设置中修改选择。").font(.footnote)
                if let message { ReviewNotice(message) }
                Button("同意并解析") { finishConsent(mode, online: true) }
                    .buttonStyle(DesignButtonStyle())
                    .disabled(!settings.consent.providerModelTraining && !allowProviderModelTraining)
                Button("仅在本机解析") { finishConsent(mode, online: false) }.buttonStyle(DesignButtonStyle(primary: false))
            }.navigationTitle("AI 课表解析").navigationBarTitleDisplayMode(.inline)
                .onAppear { allowProviderModelTraining = settings.consent.providerModelTraining }
        }.presentationDetents([.medium, .large])
    }

    private func finishConsent(_ mode: ImportMode, online: Bool) {
        perform {
            let modelTraining: Bool? = if online {
                settings.consent.providerModelTraining ? nil : allowProviderModelTraining
            } else {
                settings.needsExplanation(.providerModelTraining) ? false : nil
            }
            try settings.setCourseImportConsent(allow: online, includesImages: mode == .photo,
                providerModelTraining: modelTraining)
            consentMode = nil
            parse(mode, online: online)
        }
    }

    private func parse(_ mode: ImportMode, online: Bool) {
        guard !locked else { return }
        message = nil
        switch mode {
        case .photo:
            parseController.startParsing(localOnly: !online || !model.canParseImages, fallbackToLocal: true)
        case .text:
            perform {
                try parseController.startTextParsing(pastedText, useAI: online)
                if model.screen == .review {
                    pastedText = ""
                    self.mode = nil
                    if !online { message = "已在本机拆分课表。" }
                }
            }
        }
    }

    private func importPhotos(_ selection: [PhotosPickerItem]) {
        importing = true
        let version = model.draft?.version
        Task {
            defer { importing = false; photos = [] }
            do {
                var images: [Data] = []
                for item in selection {
                    guard let data = try await item.loadTransferable(type: Data.self), UIImage(data: data) != nil else {
                        message = "无法读取所选图片，请重新选择。"; return
                    }
                    images.append(data)
                }
                guard version == model.draft?.version, !locked else { return }
                try model.addImages(images)
                message = nil
            } catch { report(error) }
        }
    }

    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            message = "此设备无法使用相机，可从相册选择图片。"; return
        }
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { camera = true }
        else { cameraExplanation = true }
    }

    private func perform(_ action: () throws -> Void) {
        message = nil
        do { try action() } catch { report(error) }
    }

    private func report(_ error: any Error) {
        switch error {
        case CaptureError.imageLimit: message = "单次最多 \(SelectedImages.maxCount) 张图片，已添加的图片仍保留。"
        case CaptureError.emptyContent: message = "未找到目标日期的课表内容，请核对日期或手动添加分段。"
        case CaptureError.workoutActive: message = "已开始训练，课表计划已锁定。"
        case CaptureError.pendingPlanChanged: message = "待练课表已变化或已开练，草稿仍保留。"
        default: message = "操作未能保存，原有内容仍保留，请重试。"
        }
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

struct CaptureHeading: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: 8) {
            SlashBrandMark().foregroundStyle(SlashWODColor.accent.color(for: scheme))
            Text(title).font(.headline)
        }.accessibilityAddTraits(.isHeader)
    }
}
