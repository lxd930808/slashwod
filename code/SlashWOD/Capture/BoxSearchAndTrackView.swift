import SlashWODCore
import SlashWODUI
import SwiftUI
import UIKit

struct BoxSearchAndTrackView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case tracks = "同日多班次 / 纠错版"
        case search = "搜索或新建 Box"
        var id: Self { self }
    }

    let gateway: any BoxChannelGateway
    let confirmedPlan: ConfirmedPlan?
    let calendar: Calendar
    let onPublished: (BoxWorkoutVersion) -> Void
    let onChanged: () -> Void
    let onImport: (BoxWorkoutVersion) throws -> Void

    private struct ScheduleReloadID: Equatable {
        let boxID: BoxChannel.ID?
        let revision: Int
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab
    @State private var query = ""
    @State private var results: BoxChannelRead<[BoxChannel]>?
    @State private var schedule: BoxChannelRead<BoxDailySchedule>?
    @State private var scheduleRevision = 0
    @State private var selectedTrackName: String?
    @State private var actionTask: Task<Void, Never>?
    @State private var actionID: UUID?
    @State private var failure: String?
    @State private var creation: NewBoxChannel?
    @State private var name = ""
    @State private var city = ""
    @State private var tracks = BoxChannel.defaultTracks.joined(separator: " / ")
    @State private var locally = false
    @State private var publisher: BoxWorkoutEditor.Route?
    @State private var publication: BoxWorkoutVersion?
    @State private var invitation: BoxChannel?
    @State private var pendingImport: BoxWorkoutVersion?

    private var loading: Bool { actionTask != nil }

    init(gateway: any BoxChannelGateway, confirmedPlan: ConfirmedPlan?, calendar: Calendar, initialTab: Tab,
         onPublished: @escaping (BoxWorkoutVersion) -> Void, onChanged: @escaping () -> Void,
         onImport: @escaping (BoxWorkoutVersion) throws -> Void) {
        self.gateway = gateway
        self.confirmedPlan = confirmedPlan
        self.calendar = calendar
        self.onPublished = onPublished
        self.onChanged = onChanged
        self.onImport = onImport
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        ReviewPage(topPadding: 12) {
            Picker("频道管理", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(minHeight: 44)
            if let failure { ReviewNotice(failure) }
            if tab == .tracks { classTab } else { searchTab }
        }
        .navigationTitle("多班次与场馆管理")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ScheduleReloadID(boxID: gateway.currentBox?.id, revision: scheduleRevision)) {
            await loadSchedule()
        }
        .task(id: tab == .search ? query : nil) {
            if tab == .search {
                do {
                    try await Task.sleep(for: .milliseconds(200))
                    let response = try await gateway.search(query)
                    try Task.checkCancellation()
                    results = response
                } catch is CancellationError {
                } catch { failure = error.localizedDescription }
            }
        }
        .onDisappear {
            actionTask?.cancel()
            actionID = nil
            actionTask = nil
        }
        .onChange(of: tab) { _, _ in failure = nil }
        .onChange(of: name) { _, _ in creation = nil }
        .onChange(of: city) { _, _ in creation = nil }
        .onChange(of: tracks) { _, _ in creation = nil }
        .onChange(of: locally) { _, _ in creation = nil }
        .sheet(item: $publisher) { route in
            BoxWorkoutEditor(route: route, gateway: gateway) { version in
                publication = version
                onPublished(version)
                onChanged()
                scheduleRevision += 1
            } onConflict: {
                scheduleRevision += 1
            }
        }
        .sheet(item: $invitation) { box in
            let url = gateway.shareURL(for: .invitation(box.id))
            NavigationStack {
                ReviewPage {
                    ReviewCard {
                        Text(box.name).font(.title2.bold())
                        if box.isLocal { Text("本机场馆邀请只在这台设备有效。").font(.footnote) }
                        BoxChannelQRCode(url: url, size: 180).frame(maxWidth: .infinity)
                        ShareLink(item: url) { Label("分享场馆邀请", systemImage: "square.and.arrow.up") }
                            .buttonStyle(DesignButtonStyle())
                    }
                }.navigationTitle("白板邀请二维码").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { invitation = nil } } }
            }
        }
    }

    private var selectedTrack: BoxDailyTrack? {
        let tracks = schedule?.value.tracks ?? []
        return tracks.first { $0.id == selectedTrackName } ?? tracks.first { $0.latest != nil } ?? tracks.first
    }

    @ViewBuilder private var classTab: some View {
        if let box = gateway.currentBox?.box {
            if let publication, publication.boxID == box.id {
                ReviewCard {
                    Text("\(publication.trackName) · v\(publication.versionNumber) 已发布").font(.headline)
                    Button("查看口令与二维码") { dismiss() }.buttonStyle(DesignButtonStyle())
                }
            }
            ReviewCard {
                Text(box.name).font(.title3.bold())
                Text(Date(), format: .dateTime.month().day().weekday()).font(.subheadline).foregroundStyle(.secondary)
                if schedule?.isCached == true { Text("离线 · 显示上次获取的课表").font(.footnote).foregroundStyle(.secondary) }
                if let schedule, schedule.value.box.id == box.id {
                    ForEach(schedule.value.tracks) { track in trackRow(track) }
                } else {
                    Button("刷新今日课表") { scheduleRevision += 1 }.frame(minHeight: 44).disabled(loading)
                }
                Button("场馆邀请二维码") { invitation = box }.frame(minHeight: 44).disabled(loading)
            }
            if let track = selectedTrack, schedule?.value.box.id == box.id {
                trackActions(track: track, box: box)
            }
        } else {
            ReviewCard {
                Text("先订阅一个场馆").font(.headline)
                Button("搜索或新建 Box") { tab = .search }.buttonStyle(DesignButtonStyle())
            }
        }
    }

    private func trackRow(_ track: BoxDailyTrack) -> some View {
        let selected = track.id == selectedTrack?.id
        return Button {
            selectedTrackName = track.id
            pendingImport = nil
            failure = nil
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(track.trackName + (track.latest.map { " · v\($0.versionNumber)" } ?? "")).font(.subheadline.bold())
                if let latest = track.latest {
                    Text(latest.stages.map(\.text).joined(separator: " · ")).font(.footnote).lineLimit(2)
                    Text("已同步 \(latest.syncCount) 次").font(.caption.bold())
                        .foregroundStyle(SlashWODColor.confirmed.color(for: scheme))
                } else {
                    Text("今日尚未发布").font(.footnote)
                }
            }
            .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12)
            .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(SlashWODColor.accent.color(for: scheme), lineWidth: 2)
                }
            }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func trackActions(track: BoxDailyTrack, box: BoxChannel) -> some View {
        ReviewCard {
            if let latest = track.latest {
                Text("当前版本 · v\(latest.versionNumber)").font(.headline)
                versionSummary(latest)
                if !track.history.isEmpty {
                    DisclosureGroup("历史版本（\(track.history.count)）") {
                        ForEach(track.history) { version in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("v\(version.versionNumber)").font(.subheadline.bold())
                                versionSummary(version)
                                Text(version.stages.map(\.text).joined(separator: "\n")).font(.footnote)
                            }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                AdaptiveRow {
                    Button("提交纠错修订版") { openEditor(box: box, track: track, revising: latest) }
                        .buttonStyle(DesignButtonStyle(primary: false)).disabled(loading)
                    Button("同步所选班次到今日") { sync(latest) }.buttonStyle(DesignButtonStyle()).disabled(loading)
                }
            }
            if confirmedPlan != nil {
                Button("发布已核对课表") { openEditor(box: box, track: track, revising: nil) }
                    .buttonStyle(DesignButtonStyle(primary: track.latest == nil)).disabled(loading)
            } else if track.latest == nil {
                Text("在今日核对一份课表后，即可发布到此班次。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func versionSummary(_ version: BoxWorkoutVersion) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(version.createdAt, format: .dateTime.month().day().hour().minute()).font(.caption)
            if let author = version.authorNickname { Text("@\(author)").font(.caption) }
            if let note = version.revisionNote {
                Text(note).font(.subheadline).foregroundStyle(SlashWODColor.attention.color(for: scheme))
            }
        }
    }

    private var searchTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            ReviewCard {
                Text("搜索城市或场馆名称").font(.headline)
                TextField("例如：上海 静安", text: $query).textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled().frame(minHeight: 44)
                if results?.isCached == true {
                    Text("离线 · 显示本机场馆和已缓存的结果").font(.footnote).foregroundStyle(.secondary)
                }
                if let results {
                    if results.value.isEmpty { Text("未找到匹配的场馆").font(.subheadline) }
                    ForEach(results.value) { box in
                        AdaptiveRow {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(box.name).font(.subheadline.bold())
                                Text("\(box.city) · \(box.isLocal ? "本机" : "云频道")").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if gateway.currentBox?.id == box.id {
                                Text("当前场馆").font(.caption.bold())
                            } else {
                                Button("切换订阅") { subscribe(box) }.frame(minHeight: 44).disabled(loading)
                            }
                        }
                    }
                } else {
                    ProgressView("正在搜索场馆")
                }
            }
            ReviewCard {
                Text("新建场馆频道").font(.headline)
                TextField("场馆或社群名称", text: $name).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                TextField("城市", text: $city).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                TextField("默认班次，以 / 分隔", text: $tracks).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    .accessibilityLabel("默认班次，以斜杠分隔")
                if results?.isCached == true {
                    Toggle("仅在本机创建", isOn: $locally).frame(minHeight: 44)
                }
                Button("创建场馆并生成邀请二维码", action: createBox)
                    .buttonStyle(DesignButtonStyle()).disabled(loading || name.isEmpty || city.isEmpty)
            }
        }
    }

    private func createBox() {
        guard !loading else { return }
        let id = UUID()
        actionID = id
        failure = nil
        actionTask = Task {
            defer {
                if actionID == id {
                    actionID = nil
                    actionTask = nil
                }
            }
            do {
                let input = try creation ?? NewBoxChannel(name: name, city: city, defaultTracks: tracks.components(separatedBy: "/"))
                creation = input
                let box = try await gateway.create(input, locally: results?.isCached == true && locally)
                try Task.checkCancellation()
                guard actionID == id else { return }
                try gateway.subscribe(to: box)
                onChanged()
                selectedTrackName = nil
                invitation = box
                tab = .tracks
            } catch is CancellationError {
            } catch {
                if actionID == id { failure = error.localizedDescription }
            }
        }
    }

    private func subscribe(_ box: BoxChannel) {
        guard !loading else { return }
        do {
            try gateway.subscribe(to: box)
            onChanged()
            selectedTrackName = nil
            pendingImport = nil
            tab = .tracks
        } catch { failure = error.localizedDescription }
    }

    private func loadSchedule() async {
        guard let box = gateway.currentBox?.box else { schedule = nil; return }
        do {
            let result = try await gateway.daily(boxID: box.id, day: todayCalendarDay(Date(), calendar: calendar))
            try Task.checkCancellation()
            if gateway.currentBox?.id == box.id {
                schedule = result
                failure = nil
            }
        } catch is CancellationError {
        } catch {
            if gateway.currentBox?.id == box.id { failure = error.localizedDescription }
        }
    }

    private func openEditor(box: BoxChannel, track: BoxDailyTrack, revising: BoxWorkoutVersion?) {
        guard !loading, let content = revising?.trainingContent ?? confirmedPlan?.content else { return }
        do {
            publisher = BoxWorkoutEditor.Route(box: box, day: try todayCalendarDay(Date(), calendar: calendar),
                track: track.trackName, base: track.latest?.versionNumber, content: content)
        } catch { failure = error.localizedDescription }
    }

    private func sync(_ latest: BoxWorkoutVersion) {
        guard !loading else { return }
        let id = UUID()
        actionID = id
        failure = nil
        actionTask = Task {
            defer {
                if actionID == id {
                    actionID = nil
                    actionTask = nil
                }
            }
            do {
                let version: BoxWorkoutVersion
                if let pendingImport, pendingImport.id == latest.id { version = pendingImport }
                else {
                    version = try await gateway.claim(BoxShareCode(latest.shareCode))
                    try Task.checkCancellation()
                    guard actionID == id else { return }
                }
                pendingImport = version
                try onImport(version)
            } catch is CancellationError {
            } catch CaptureError.existingDraft {
                if actionID == id { failure = "课表已取回。请先处理今日页的录入草稿，再同步。" }
            } catch {
                if actionID == id { failure = error.localizedDescription }
            }
        }
    }
}

private struct BoxWorkoutEditor: View {
    struct Route: Identifiable {
        let id = UUID()
        let box: BoxChannel
        let day: CalendarDay
        let track: String
        let base: Int?
        let content: TrainingContent
    }

    let route: Route
    let gateway: any BoxChannelGateway
    let onPublish: (BoxWorkoutVersion) -> Void
    let onConflict: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var publicationID = UUID()
    @State private var stages: [WorkoutStage]
    @State private var nickname = ""
    @State private var note = ""
    @State private var failure: String?
    @State private var busy = false
    @State private var conflict = false

    init(route: Route, gateway: any BoxChannelGateway, onPublish: @escaping (BoxWorkoutVersion) -> Void,
         onConflict: @escaping () -> Void) {
        self.route = route
        self.gateway = gateway
        self.onPublish = onPublish
        self.onConflict = onConflict
        _stages = State(initialValue: route.content.effectiveStages)
    }

    var body: some View {
        NavigationStack {
            ReviewPage {
                ReviewCard {
                    Text("\(route.box.name) · \(route.track)").font(.headline)
                    Text(route.box.isLocal ? "课表仅保存在本机频道。" : "课表、修订说明和你填写的昵称会发布到公开频道。")
                        .font(.footnote).foregroundStyle(.secondary)
                    TextField("发布昵称（可选）", text: $nickname).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    if let base = route.base {
                        Text("基于 v\(base) 提交修订").font(.subheadline.bold())
                        TextField("修订说明", text: $note, axis: .vertical)
                            .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    }
                }
                ForEach($stages) { $stage in
                    ReviewCard {
                        Text(stage.title).font(.headline)
                        if route.base == nil { Text(stage.text).font(.subheadline) }
                        else {
                            TextField("训练内容", text: $stage.text, axis: .vertical)
                                .lineLimit(3...8).textFieldStyle(.roundedBorder)
                                .accessibilityLabel(stage.title + "训练内容")
                        }
                    }
                }
                if let failure { ReviewNotice(failure) }
                if conflict {
                    Button("返回最新版本") { dismiss() }.buttonStyle(DesignButtonStyle())
                } else {
                    Button(route.base == nil ? "发布并生成口令" : "发布修订版", action: publish)
                        .buttonStyle(DesignButtonStyle()).disabled(busy)
                }
            }
            .disabled(busy)
            .navigationTitle(route.base == nil ? "发布已核对课表" : "提交纠错修订版")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
        }
        .onChange(of: stages) { _, _ in publicationID = UUID() }
        .onChange(of: nickname) { _, _ in publicationID = UUID() }
        .onChange(of: note) { _, _ in publicationID = UUID() }
    }

    private func publish() {
        guard !busy else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                let content = route.base == nil ? route.content : revisedContent()
                let input = try BoxWorkoutPublication(id: publicationID, day: route.day, trackName: route.track,
                    content: content, authorNickname: nickname, revisionNote: note, basedOnVersion: route.base)
                let version = try await gateway.publish(boxID: route.box.id, publication: input)
                onPublish(version)
                dismiss()
            } catch BoxChannelError.conflict {
                conflict = true
                failure = "已有馆友发布了新版。请返回查看，再决定如何修订。"
                onConflict()
            } catch { failure = error.localizedDescription }
        }
    }

    private func revisedContent() -> TrainingContent {
        let updated = zip(stages, route.content.effectiveStages).map { edited, original in
            var stage = edited
            if stage.text != original.text, original.timer == nil || original.timer == StageTimerSpec.infer(from: original.text) {
                stage.timer = StageTimerSpec.infer(from: stage.text)
            }
            return stage
        }
        let revision = TrainingContent.fromStages(updated)
        func section(_ part: TrainingPart) -> TrainingSection {
            .init(text: revision[part].text, unitStatus: revision[part].unitStatus,
                  defaultWeightUnit: route.content[part].defaultWeightUnit)
        }
        return .init(strengthAndSkill: section(.strengthAndSkill), wod: section(.wod),
                     conditioning: section(.conditioning), stages: updated)
    }
}
