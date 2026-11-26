#if os(iOS)
import AVFoundation
import PhotosUI
import SlashWODCore
import SwiftUI
import UIKit

public extension EnvironmentValues {
    @Entry var freeWorkoutBoxChannel: (any BoxChannelGateway)? = nil
}

public struct FreeWorkoutBindView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.freeWorkoutBoxChannel) private var boxChannel
    @Environment(\.colorScheme) private var scheme
    @State private var choice: CourseChoice?
    @State private var swapped = false
    @State private var boxChoices: [CourseChoice] = []
    @State private var boxIssue: String?
    @State private var issue: String?
    @State private var whiteboardText = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var capturedPhoto: Data?
    @State private var readingPhoto = false
    @State private var cameraOpen = false
    @State private var explainCamera = false
    private let record: TrainingRecord
    private let repository: any TrainingReviewRepository
    private let calendar: Calendar
    private let onBound: (TrainingRecord) -> Void

    public init(record: TrainingRecord, repository: any TrainingReviewRepository, calendar: Calendar,
                onBound: @escaping (TrainingRecord) -> Void = { _ in }) {
        self.record = record
        self.repository = repository
        self.calendar = calendar
        self.onBound = onBound
    }

    public var body: some View {
        let preview = choice.flatMap { try? FreeWorkoutBinder.alignSegments(record: record, plan: $0.plan, swapped: swapped) }
        ReviewPage {
            ReviewCard {
                Text("套用课表").font(.headline)
                if let pending = repository.snapshot().contents.preparation.pendingPlan {
                    courseButton(.init(title: "当前待练", plan: pending))
                }
                ForEach(boxChoices) { courseButton($0) }
                if let boxIssue { Text(boxIssue).font(.footnote).foregroundStyle(.secondary) }
            }
            addWhiteboard
            if let preview { mappingPreview(preview) }
            else if choice != nil { ReviewNotice("课表没有可对齐的阶段，请换一份课表。") }
            if let issue { ReviewNotice(issue) }
        }
        .navigationTitle("补绑课表")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button("确认绑定", action: bind).buttonStyle(DesignButtonStyle())
                .disabled(preview == nil)
                .padding(.horizontal, 20).padding(.vertical, 8)
                .background(SlashWODColor.background.color(for: scheme))
        }
        .task { await loadBoxCourses() }
        .task(id: selectedPhoto) {
            guard let selectedPhoto else { return }
            do {
                guard let data = try await selectedPhoto.loadTransferable(type: Data.self) else { throw CaptureError.invalidImage }
                try Task.checkCancellation()
                await recognizePhoto(data)
            } catch is CancellationError {
            } catch { issue = "照片读取失败，可以粘贴白板文字。" }
        }
        .sheet(isPresented: $cameraOpen) {
            CameraPicker { data in
                guard let data else { issue = "未取得照片，请重试。"; return }
                Task { await recognizePhoto(data) }
            }
        }
        .alert("允许拍摄白板", isPresented: $explainCamera) {
            Button("继续") { Task { await requestCamera() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("相机用于拍摄训练课表，文字在设备上识别。")
        }
    }

    private var addWhiteboard: some View {
        ReviewCard {
            Text("补拍或粘贴白板").font(.headline)
            HStack {
                Button("拍白板", systemImage: "camera", action: openCamera)
                    .buttonStyle(DesignButtonStyle(primary: false))
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("从相册选择", systemImage: "photo")
                }.buttonStyle(DesignButtonStyle(primary: false))
            }.disabled(readingPhoto)
            if readingPhoto { ProgressView("正在识别白板文字") }
            TextField("粘贴白板课表，或核对识别文字", text: $whiteboardText, axis: .vertical)
                .lineLimit(3...8).padding(10)
                .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 10))
                .onChange(of: whiteboardText) { _, text in
                    if choice?.whiteboardText != nil && choice?.whiteboardText != text { choice = nil }
                }
            if capturedPhoto != nil {
                Button("移除已选白板照片", role: .destructive) {
                    capturedPhoto = nil
                    if choice?.whiteboardText != nil { choice = nil }
                }
            }
            Button("预览白板分段", action: previewWhiteboard)
                .disabled(readingPhoto || whiteboardText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func courseButton(_ course: CourseChoice) -> some View {
        Button {
            choice = course
            swapped = false
            issue = nil
        } label: {
            Label(course.title, systemImage: choice?.id == course.id ? "checkmark.circle.fill" : "calendar")
        }.buttonStyle(DesignButtonStyle(primary: choice?.id == course.id))
    }

    private func mappingPreview(_ preview: TrainingRecord) -> some View {
        let stages = FreeWorkoutBinder.formalStages(in: preview.startSnapshot.content)
        let usedIDs = Set(preview.segments.filter { $0.kind == .active }.compactMap(\.stageID))
        let canSwap = stages.count > 1 && preview.segments.filter { $0.kind == .active }.count > 1
        let samples = (try? TrainingStatistics.heartRate(for: preview))?.runs.flatMap(\.samples) ?? []
        return ReviewCard {
            Text("分段映射预览").font(.headline)
            if canSwap {
                Button(swapped ? "恢复默认顺序" : "手动对调前两段") { swapped.toggle() }
            }
            ForEach(Array(preview.segments.enumerated()), id: \.offset) { index, segment in
                let stage = stages.first { $0.id == segment.stageID }
                let seconds = segment.totalDuration(excluding: record.pauses)
                VStack(alignment: .leading, spacing: 5) {
                    if segment.kind == .transition {
                        Label("阶段过渡", systemImage: "pause.circle").font(.subheadline.bold())
                    } else {
                        Text(stage?.title ?? "未匹配实测段").font(.subheadline.bold())
                        if let stage { Text(stage.text).font(.footnote).foregroundStyle(.secondary) }
                    }
                    let rounds = segment.kind == .active ? preview.rounds?.filter {
                        $0.stageID == segment.stageID && $0.part == segment.part
                            && $0.timestamp >= segment.interval.start && $0.timestamp <= segment.interval.end
                    } ?? [] : []
                    let count = rounds.count
                    let heartRates = samples.filter {
                        $0.timestamp >= segment.interval.start && ($0.timestamp < segment.interval.end
                            || ($0.timestamp == segment.interval.end && segment.interval.end == preview.recordedThrough))
                    }
                    let activeNumber = preview.segments.prefix(index + 1).filter { $0.kind == .active }.count
                    Text(segment.kind == .transition ? elapsed(seconds)
                         : "实测第 \(activeNumber) 段 · \(elapsed(seconds))" + (count > 0 ? " · \(count) 次打点" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                    if !heartRates.isEmpty {
                        let average = heartRates.reduce(0) { $0 + $1.beatsPerMinute / Double(heartRates.count) }
                        Text("已采样均心率 \(average.formatted(.number.precision(.fractionLength(0)))) bpm")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !rounds.isEmpty {
                        Text(roundSummary(rounds, in: segment))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 10))
            }
            ForEach(stages.filter { !usedIDs.contains($0.id) }) { stage in
                Label("\(stage.title) · 无实测分段", systemImage: "minus.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func roundSummary(_ rounds: [TrainingRound], in segment: TimedSegment) -> String {
        var start = segment.interval.start
        let splits = rounds.prefix(8).map { round in
            defer { start = round.timestamp }
            guard let interval = try? RecordedInterval(start: start, end: round.timestamp) else { return "—" }
            return elapsed(TimedSegment(part: segment.part, interval: interval).totalDuration(excluding: record.pauses))
        }
        return "打点用时 " + splits.joined(separator: " / ") + (rounds.count > splits.count ? " / …" : "")
    }

    private func elapsed(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    private func loadBoxCourses() async {
        guard let boxChannel, let box = boxChannel.currentBox?.box else {
            boxIssue = "尚未订阅同馆频道，可套用待练或补录白板。"
            return
        }
        do {
            let today = try CalendarDay(date: Date(), calendar: calendar)
            let schedule = try await boxChannel.daily(boxID: box.id, day: today)
            let unit = repository.snapshot().contents.displayPreferences.weightUnit
            boxChoices = try schedule.value.tracks.compactMap { track in
                guard let version = track.latest else { return nil }
                let content = version.trainingContent
                let frozen = TrainingContent(strengthAndSkill: content.strengthAndSkill.frozen(defaultUnit: unit),
                    wod: content.wod.frozen(defaultUnit: unit), conditioning: content.conditioning.frozen(defaultUnit: unit),
                    stages: content.stages)
                let plan = try makePlan(content: frozen, day: today, id: version.id, boxReference: version.reference)
                return CourseChoice(title: "\(box.name) · \(track.trackName)", plan: plan)
            }
            boxIssue = boxChoices.isEmpty ? "同馆今日暂无课表。" : schedule.isCached ? "已显示本机缓存的同馆课表。" : nil
        } catch is CancellationError {
        } catch { boxIssue = "同馆课表暂不可用，可套用待练或补录白板。" }
    }

    private func previewWhiteboard() {
        do {
            let content = TrainingContent.fromStages(CourseStageParser.stages(in: whiteboardText),
                defaultWeightUnit: repository.snapshot().contents.displayPreferences.weightUnit)
            let image = capturedPhoto.map { _ in ImageID(UUID()) }
            let plan = try makePlan(content: content, day: record.attributionDay(in: calendar), id: UUID(), image: image)
            choice = CourseChoice(title: "补录白板", plan: plan, whiteboardText: whiteboardText)
            swapped = false
            issue = nil
        } catch { issue = "课表暂未识别到可用阶段，请核对文字。" }
    }

    private func makePlan(content: TrainingContent, day: CalendarDay, id: UUID,
                          image: ImageID? = nil, boxReference: BoxPlanReference? = nil) throws -> ConfirmedPlan {
        guard !FreeWorkoutBinder.formalStages(in: content).isEmpty else { throw CaptureError.emptyContent }
        return try ConfirmedPlan(id: PlanID(id), version: PlanVersionID(id), enteredOn: day, content: content,
            watchSync: .notRequested, recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested),
            whiteboardImages: image.map { [$0] } ?? [], boxReference: boxReference)
    }

    private func bind() {
        guard let choice else { return }
        do {
            let bound = try repository.bindFreeWorkout(record.id, to: choice.plan, swapped: swapped,
                photo: choice.whiteboardText == nil ? nil : capturedPhoto)
            onBound(bound)
            dismiss()
        } catch {
            issue = "课表绑定未能保存，请重试。"
        }
    }

    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            issue = "此设备无法拍照，可从相册选择或粘贴文字。"
            return
        }
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { cameraOpen = true }
        else { explainCamera = true }
    }

    private func requestCamera() async {
        if await AVCaptureDevice.requestAccess(for: .video) { cameraOpen = true }
        else { issue = "未获得相机权限，可从相册选择或粘贴文字。" }
    }

    private func recognizePhoto(_ data: Data) async {
        readingPhoto = true
        defer { readingPhoto = false }
        if choice?.whiteboardText != nil { choice = nil }
        do {
            let photo = try WhiteboardImage.jpeg(from: data, maximumEdge: 2400, quality: 0.85)
            capturedPhoto = photo
            let sources = try await CaptureTextRecognition().recognize([(ImageID(UUID()), photo)], progress: { _ in })
            try Task.checkCancellation()
            var occurrences = Set<String>()
            let text = sources.filter { occurrences.insert($0.occurrence).inserted }.map(\.text).joined(separator: "\n")
            if !whiteboardText.isEmpty { whiteboardText += "\n\n" }
            whiteboardText += text
            issue = nil
        } catch is CancellationError {
        } catch { issue = "白板文字未能识别，可手动输入或粘贴后继续绑定。" }
    }

    private struct CourseChoice: Identifiable {
        var id: PlanID { plan.id }
        let title: String
        let plan: ConfirmedPlan
        var whiteboardText: String? = nil
    }
}
#endif
