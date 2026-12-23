import SlashWODCore
import SlashWODUI
import SwiftUI
import UIKit

struct BoxSearchAndTrackView<TopContent: View, ExtraContent: View>: View {
    private enum Mode: String, CaseIterable {
        case member = "学员选用"
        case coach = "教练多天编排"
    }

    private enum DirectoryTab: String, CaseIterable {
        case search = "搜索场馆"
        case create = "新建场馆"
    }

    let gateway: any BoxChannelGateway
    let confirmedPlan: ConfirmedPlan?
    let calendar: Calendar
    let services: CaptureServices
    @Binding var showsSearch: Bool
    let onPublished: (BoxWorkoutVersion) -> Void
    let onImport: (BoxWorkoutVersion, CalendarDay) -> Void
    let onShare: (BoxWorkoutVersion) -> Void
    let onBoxRemoved: (BoxChannel, Bool) -> Void
    @ViewBuilder let topContent: () -> TopContent
    @ViewBuilder let extraContent: () -> ExtraContent

    private struct ScheduleReloadID: Equatable {
        let boxID: BoxChannel.ID?
        let day: CalendarDay?
        let revision: Int
    }

    private struct SearchReloadID: Equatable {
        let active: Bool
        let query: String
        let revision: Int
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var mode = Mode.member
    @State private var directoryTab = DirectoryTab.search
    @State private var date = Date()
    @State private var editorWorkspaces: [BoxEditorKey: BoxEditorWorkspace] = [:]
    @State private var query = ""
    @State private var results: BoxChannelRead<[BoxChannel]>?
    @State private var searchRevision = 0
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
    @State private var invitation: BoxChannel?
    @State private var pendingRemoval: BoxChannel?
    @State private var copiedInvitation = false

    private var loading: Bool { actionTask != nil }
    private var willCreateLocally: Bool { !gateway.isCloudConfigured || (results?.isCached == true && locally) }

    private var day: CalendarDay? { try? todayCalendarDay(date, calendar: calendar) }
    private var today: CalendarDay? { try? todayCalendarDay(.now, calendar: calendar) }
    private var visibleSchedule: BoxChannelRead<BoxDailySchedule>? {
        guard schedule?.value.workoutDate == day?.isoDateString, schedule?.value.box.id == gateway.currentBox?.id else { return nil }
        return schedule
    }

    var body: some View {
        ReviewPage(topPadding: 12) {
            topContent()
            if let failure { ReviewNotice(failure) }
            if showsSearch {
                searchTab
            } else {
                if typeSize.isAccessibilitySize {
                    modePicker.pickerStyle(.menu)
                } else {
                    modePicker.pickerStyle(.segmented)
                }
                classTab
                extraContent()
            }
        }
        .navigationTitle(showsSearch ? (directoryTab == .create ? "新建场馆" : "搜索或新建场馆") : "馆里的计划")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if showsSearch {
                    Button("返回馆课") {
                        showsSearch = false
                        failure = nil
                    }
                } else {
                    Menu {
                        Button("新建场馆", systemImage: "plus") { openDirectory(.create) }
                        Button("搜索切换场馆", systemImage: "magnifyingglass") { openDirectory(.search) }
                        if let box = gateway.currentBox?.box {
                            Divider()
                            Button(gateway.canDeleteLocally(box) ? "删除当前场馆" : "退出当前场馆",
                                   systemImage: "trash", role: .destructive) {
                                pendingRemoval = box
                            }
                        }
                    } label: {
                        Label("管理场馆", systemImage: "plus.circle")
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ScheduleReloadID(boxID: gateway.currentBox?.id, day: day, revision: scheduleRevision)) {
            await loadSchedule()
        }
        .task(id: SearchReloadID(active: showsSearch, query: query, revision: searchRevision)) {
            if showsSearch {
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
        .onChange(of: date) { _, _ in selectedTrackName = nil; failure = nil }
        .onChange(of: name) { _, _ in creation = nil }
        .onChange(of: city) { _, _ in creation = nil }
        .onChange(of: tracks) { _, _ in creation = nil }
        .onChange(of: locally) { _, _ in creation = nil }
        .sheet(item: $publisher, onDismiss: { scheduleRevision += 1 }) { route in
            BoxWorkoutEditor(route: route, services: services, calendar: calendar) { version in
                onPublished(version)
                editorWorkspaces[route.key] = nil
            }
        }
        .sheet(item: $invitation, onDismiss: { copiedInvitation = false }) { box in
            let url = gateway.shareURL(for: .invitation(box.id))
            NavigationStack {
                ReviewPage {
                    ReviewCard {
                        Text(box.name).font(.title2.bold())
                        if box.isLocal {
                            ReviewNotice(gateway.isCloudConfigured
                                ? "这是仅保存在本机的场馆，未同步到云端，无法邀请其他手机加入。请联网后重新创建云端场馆。"
                                : "当前安装包未连接云端同馆服务，这是仅保存在本机的场馆，无法邀请其他手机加入。")
                        } else {
                            Text("\(box.city) · 扫码或打开链接即可在另一台手机加入").font(.footnote).foregroundStyle(.secondary)
                            BoxChannelQRCode(url: url, size: 180).frame(maxWidth: .infinity)
                            if copiedInvitation {
                                Label("已复制邀请链接", systemImage: "checkmark.circle").font(.footnote)
                            }
                            AdaptiveRow {
                                Button("复制链接") {
                                    UIPasteboard.general.string = url.absoluteString
                                    copiedInvitation = true
                                }.buttonStyle(DesignButtonStyle(primary: false))
                                ShareLink(item: url) { Label("分享场馆邀请", systemImage: "square.and.arrow.up") }
                                    .buttonStyle(DesignButtonStyle())
                            }
                        }
                    }
                }.navigationTitle("白板邀请二维码").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { invitation = nil } } }
            }
        }
        .confirmationDialog(
            pendingRemoval.map { gateway.canDeleteLocally($0) ? "删除本机场馆「\($0.name)」？" : "退出场馆「\($0.name)」？" } ?? "",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            if let box = pendingRemoval {
                Button(gateway.canDeleteLocally(box) ? "删除场馆" : "退出场馆", role: .destructive) {
                    pendingRemoval = nil
                    removeBox(box)
                }
            }
            Button("取消", role: .cancel) { pendingRemoval = nil }
        } message: {
            if let box = pendingRemoval {
                Text(gateway.canDeleteLocally(box)
                     ? "将同时删除该本机场馆及本机发布的课表，删除后不可恢复。"
                     : "将从本机已订阅列表中移除，之后可随时重新搜索订阅。")
            }
        }
    }

    private var modePicker: some View {
        Picker("馆课模式", selection: $mode) {
            ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.frame(minHeight: 44)
    }

    private var selectedTrack: BoxDailyTrack? {
        let tracks = visibleSchedule?.value.tracks ?? []
        return tracks.first { $0.id == selectedTrackName } ?? tracks.first { $0.latest != nil } ?? tracks.first
    }

    @ViewBuilder private var classTab: some View {
        if let box = gateway.currentBox?.box {
            ReviewCard {
                CaptureHeading(box.name)
                Text("\(box.city) · \(box.isLocal ? "仅本机场馆" : "云端场馆")")
                    .font(.caption).foregroundStyle(.secondary)
                if box.isLocal {
                    ReviewNotice(gateway.isCloudConfigured
                        ? "当前为本机场馆，仅保存在这台手机，无法邀请其他手机加入。"
                        : "当前安装包未连接云端同馆服务，场馆仅保存在本机，无法邀请其他手机加入。")
                }
                dates
                if mode == .coach {
                    DatePicker("编排日期", selection: $date, in: calendar.startOfDay(for: .now)..., displayedComponents: .date)
                }
                if visibleSchedule?.isCached == true { ReviewNotice("离线 · 显示上次获取的课表") }
                if let schedule = visibleSchedule {
                    ForEach(schedule.value.tracks) { track in trackRow(track) }
                } else {
                    if failure == nil { ProgressView("正在读取课表") }
                    else { Button("重试读取课表") { scheduleRevision += 1 }.frame(minHeight: 44) }
                }
                if !box.isLocal {
                    Button("场馆邀请二维码") { invitation = box }.frame(minHeight: 44).disabled(loading)
                }
                AdaptiveRow {
                    Button("新建场馆") { openDirectory(.create) }.frame(minHeight: 44).disabled(loading)
                    Button("切换场馆") { openDirectory(.search) }.frame(minHeight: 44).disabled(loading)
                    Button(gateway.canDeleteLocally(box) ? "删除场馆" : "退出场馆", role: .destructive) {
                        pendingRemoval = box
                    }.frame(minHeight: 44).disabled(loading)
                }
            }
            if let track = selectedTrack {
                trackActions(track: track, box: box)
            }
        } else {
            ReviewCard {
                CaptureHeading("先加入或创建一个场馆")
                if !gateway.isCloudConfigured {
                    ReviewNotice("当前安装包未连接云端同馆服务，创建的场馆仅保存在本机，无法跨手机邀请。")
                }
                AdaptiveRow {
                    Button("新建场馆") { openDirectory(.create) }.buttonStyle(DesignButtonStyle())
                    Button("搜索已有场馆") { openDirectory(.search) }.buttonStyle(DesignButtonStyle(primary: false))
                }
            }
        }
    }

    private var dates: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(0..<7) { offset in
                    if let target = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: .now)) {
                        let selected = calendar.isDate(date, inSameDayAs: target)
                        Button {
                            date = target
                        } label: {
                            VStack(spacing: 3) {
                                Text(offset == 0 ? "今天" : target.formatted(.dateTime.weekday(.abbreviated)))
                                Text(target, format: .dateTime.month().day())
                            }.font(.caption.bold()).padding(.horizontal, 9).frame(minHeight: 44)
                                .foregroundStyle((selected ? SlashWODColor.card : .textPrimary).color(for: scheme))
                                .background((selected ? SlashWODColor.accent : .fieldBackground).color(for: scheme),
                                    in: RoundedRectangle(cornerRadius: 14))
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }.scrollIndicators(.hidden).disabled(loading)
    }

    private func trackRow(_ track: BoxDailyTrack) -> some View {
        let selected = track.id == selectedTrack?.id
        return Button {
            selectedTrackName = track.id
            failure = nil
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(track.trackName + (track.latest.map { " · v\($0.versionNumber)" } ?? "")).font(.headline)
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(SlashWODColor.accent.color(for: scheme)).accessibilityHidden(true)
                    }
                }
                if let latest = track.latest {
                    Text(latest.stages.map(\.text).joined(separator: " · ")).font(.footnote).lineLimit(2)
                    Text("已同步 \(latest.syncCount) 次").font(.caption.bold())
                        .foregroundStyle(SlashWODColor.confirmed.color(for: scheme))
                } else {
                    Text("尚未发布").font(.footnote)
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
                DesignSectionTitle("当前版本 · v\(latest.versionNumber)")
                versionSummary(latest)
                Button("分享口令 / 二维码", systemImage: "qrcode") { onShare(latest) }
                    .frame(minHeight: 44)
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
                if mode == .coach {
                    Button("编辑分段并修订") { openEditor(box: box, track: track, revising: latest) }
                        .buttonStyle(DesignButtonStyle()).disabled(loading)
                } else {
                    TodayWorkoutCards(content: latest.trainingContent, recommendations: nil, track: .standard)
                    Button(day == today ? "载入今日课表" : "加入该日排期") { sync(latest) }
                        .buttonStyle(DesignButtonStyle()).disabled(loading)
                    if day != today { Text("排期到当天打开 App 自动生效。").font(.footnote).foregroundStyle(.secondary) }
                }
            } else if mode == .coach {
                Button("编排课表") { openEditor(box: box, track: track, revising: nil) }.buttonStyle(DesignButtonStyle())
            } else {
                Text("该场馆尚未发布这一天的课表。").font(.footnote).foregroundStyle(.secondary)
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
            if typeSize.isAccessibilitySize {
                directoryPicker.pickerStyle(.menu)
            } else {
                directoryPicker.pickerStyle(.segmented)
            }
            if directoryTab == .search {
                ReviewCard {
                    CaptureHeading("搜索城市或场馆名称")
                    CaptureSearchField(prompt: "例如：CrossFit Slash 或城市", query: $query)
                    if !gateway.isCloudConfigured {
                        ReviewNotice("当前安装包未连接云端同馆服务，仅显示本机示例与本机自建场馆。")
                    } else if results?.isCached == true {
                        ReviewNotice("离线 · 显示本机场馆和已缓存的结果")
                    }
                    if let results {
                        if results.value.isEmpty {
                            Text("未找到匹配的场馆").font(.subheadline)
                            Button("直接新建这个场馆") {
                                if name.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    name = query.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                                directoryTab = .create
                            }.buttonStyle(DesignButtonStyle(primary: false))
                        }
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
                                if gateway.canDeleteLocally(box) {
                                    Button("删除", role: .destructive) { pendingRemoval = box }
                                        .frame(minHeight: 44).disabled(loading)
                                }
                            }
                        }
                    } else {
                        ProgressView("正在搜索场馆")
                    }
                }
            } else {
                ReviewCard {
                    CaptureHeading("新建场馆频道")
                    if !gateway.isCloudConfigured {
                        ReviewNotice("当前安装包未连接云端同馆服务，新建的场馆仅保存在本机，无法邀请其他手机加入。")
                    }
                    TextField("场馆或社群名称", text: $name).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    TextField("城市", text: $city).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    TextField("默认班次，以 / 分隔", text: $tracks).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                        .accessibilityLabel("默认班次，以斜杠分隔")
                    if gateway.isCloudConfigured && results?.isCached == true {
                        Toggle("仅在本机创建", isOn: $locally).frame(minHeight: 44)
                        if locally {
                            Text("仅本机创建的场馆只在这台设备有效，无法邀请其他手机加入。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Button(willCreateLocally ? "创建本机场馆" : "创建场馆并生成邀请二维码", action: createBox)
                        .buttonStyle(DesignButtonStyle()).disabled(loading || name.isEmpty || city.isEmpty)
                }
            }
        }
    }

    private var directoryPicker: some View {
        Picker("场馆操作", selection: $directoryTab) {
            ForEach(DirectoryTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.frame(minHeight: 44)
    }

    private func openDirectory(_ tab: DirectoryTab) {
        directoryTab = tab
        showsSearch = true
        failure = nil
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
                let box = try await gateway.create(input, locally: willCreateLocally)
                try Task.checkCancellation()
                guard actionID == id else { return }
                try gateway.subscribe(to: box)
                selectedTrackName = nil
                name = ""
                city = ""
                creation = nil
                if !box.isLocal { invitation = box }
                showsSearch = false
            } catch is CancellationError {
            } catch {
                if actionID == id { failure = error.localizedDescription }
            }
        }
    }

    private func removeBox(_ box: BoxChannel) {
        guard !loading else { return }
        do {
            let deletedLocally = gateway.canDeleteLocally(box)
            if deletedLocally {
                try gateway.deleteLocalBox(id: box.id)
            } else {
                try gateway.unsubscribe(boxID: box.id)
            }
            editorWorkspaces = editorWorkspaces.filter { $0.key.box != box.id }
            if schedule?.value.box.id == box.id { schedule = nil }
            selectedTrackName = nil
            scheduleRevision += 1
            searchRevision += 1
            failure = nil
            onBoxRemoved(box, deletedLocally)
        } catch { failure = error.localizedDescription }
    }

    private func subscribe(_ box: BoxChannel) {
        guard !loading else { return }
        do {
            try gateway.subscribe(to: box)
            selectedTrackName = nil
            showsSearch = false
        } catch { failure = error.localizedDescription }
    }

    private func loadSchedule() async {
        guard let box = gateway.currentBox?.box, let day else { schedule = nil; return }
        do {
            let result = try await gateway.daily(boxID: box.id, day: day)
            try Task.checkCancellation()
            if gateway.currentBox?.id == box.id && self.day == day {
                schedule = result
                failure = nil
            }
        } catch is CancellationError {
        } catch {
            if gateway.currentBox?.id == box.id && self.day == day { failure = error.localizedDescription }
        }
    }

    private func openEditor(box: BoxChannel, track: BoxDailyTrack, revising: BoxWorkoutVersion?) {
        guard !loading, let day, let today else { return }
        let key = BoxEditorKey(box: box.id, day: day, track: track.trackName, version: revising?.versionNumber)
        do {
            let workspace: BoxEditorWorkspace
            if let existing = editorWorkspaces[key] { workspace = existing }
            else {
                workspace = try services.makeBoxEditor(today: today, day: day,
                    content: revising?.trainingContent ?? (confirmedPlan?.effectiveScheduledDay == day ? confirmedPlan?.content : nil))
                editorWorkspaces[key] = workspace
            }
            publisher = BoxWorkoutEditor.Route(key: key, box: box, workspace: workspace)
        } catch { failure = "暂时无法打开编排草稿，请重试。" }
    }

    private func sync(_ latest: BoxWorkoutVersion) {
        guard !loading, let day else { return }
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
                let version = try await gateway.claim(BoxShareCode(latest.shareCode))
                try Task.checkCancellation()
                guard actionID == id else { return }
                onImport(version, day)
            } catch is CancellationError {

            } catch {
                if actionID == id { failure = error.localizedDescription }
            }
        }
    }
}

private struct BoxEditorKey: Hashable {
    let box: String
    let day: CalendarDay
    let track: String
    let version: Int?
}

private struct BoxWorkoutEditor: View {
    struct Route: Identifiable {
        let id = UUID()
        let key: BoxEditorKey
        let box: BoxChannel
        let workspace: BoxEditorWorkspace
    }

    let route: Route
    let services: CaptureServices
    let calendar: Calendar
    let onPublish: (BoxWorkoutVersion) -> Void
    @State private var publicationID = UUID()
    @State private var nickname = ""
    @State private var note = ""
    @State private var lastContent: TrainingContent?

    var body: some View {
        CaptureFlowView(model: route.workspace.model, parseController: route.workspace.parser,
            settings: services.settings, calendar: calendar, fixedDay: route.key.day,
            saveLabel: route.key.version == nil ? "发布并生成口令" : "发布修订版",
            publicationFields: AnyView(fields)) { content in
                if lastContent != content { publicationID = UUID(); lastContent = content }
                let input = try BoxWorkoutPublication(id: publicationID, day: route.key.day, trackName: route.key.track,
                    content: content, authorNickname: nickname, revisionNote: note, basedOnVersion: route.key.version)
                let version = try await services.boxChannel.publish(boxID: route.box.id, publication: input)
                onPublish(version)
            }
            .onChange(of: nickname) { _, _ in publicationID = UUID() }
            .onChange(of: note) { _, _ in publicationID = UUID() }
    }

    private var fields: some View {
        ReviewCard {
            CaptureHeading("\(route.box.name) · \(route.key.track)")
            Text(ReviewText.day(route.key.day)).font(.subheadline)
            Text(route.box.isLocal ? "课表发布到本机频道。" : "分段内容、发布昵称与修订说明会公开到场馆频道。")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("发布昵称（可选）", text: $nickname).textFieldStyle(.roundedBorder).frame(minHeight: 44)
            if let base = route.key.version {
                Text("基于 v\(base) 提交修订").font(.subheadline.bold())
                TextField("修订说明", text: $note, axis: .vertical).textFieldStyle(.roundedBorder).frame(minHeight: 44)
            }
        }
    }
}

struct CaptureSearchField: View {
    let prompt: String
    @Binding var query: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $query).textFieldStyle(.plain)
                .autocorrectionDisabled().submitLabel(.search).frame(minHeight: 48)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
        }
        .padding(.leading, 14).padding(.trailing, 6)
        .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(SlashWODColor.border.color(for: scheme)))
    }
}
