import CoreImage.CIFilterBuiltins
import SlashWODCore
import SlashWODUI
import SwiftUI
import UIKit
import VisionKit

struct BoxChannelLinkRoute: Equatable, Identifiable {
    let id = UUID()
    let link: BoxChannelLink
}

struct BoxChannelSheetView: View {
    let gateway: any BoxChannelGateway
    let confirmedPlan: ConfirmedPlan?
    @Binding var incomingLink: BoxChannelLinkRoute?
    let calendar: Calendar
    let onImport: (BoxWorkoutVersion) throws -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var schedule: BoxChannelRead<BoxDailySchedule>?
    @State private var sharedVersion: BoxWorkoutVersion?
    @State private var pendingImport: BoxWorkoutVersion?
    @State private var invitedBox: BoxChannel?
    @State private var input = ""
    @State private var failure: String?
    @State private var notice: String?
    @State private var request: Task<Void, Never>?
    @State private var requestID: UUID?
    @State private var refreshTask: Task<Void, Never>?
    @State private var refreshID: UUID?
    @State private var refreshing = false
    @State private var showsScanner = false

    private var loading: Bool { request != nil }

    var body: some View {
        NavigationStack {
            ReviewPage {
                if let failure { ReviewNotice(failure) }
                if let notice { Label(notice, systemImage: "checkmark.circle").font(.subheadline) }
                if let pendingImport {
                    ReviewCard {
                        Text("\(pendingImport.trackName) · v\(pendingImport.versionNumber)").font(.headline)
                        Button("存入今日待练") { importVersion(pendingImport) }
                            .buttonStyle(DesignButtonStyle()).disabled(loading)
                    }
                }
                if let invitedBox {
                    ReviewCard {
                        Text("场馆邀请").font(.caption.bold()).foregroundStyle(.secondary)
                        Text(invitedBox.name).font(.headline)
                        Button("订阅此场馆") { subscribe(invitedBox) }
                            .buttonStyle(DesignButtonStyle()).disabled(loading)
                    }
                }
                if let version = sharedVersion ?? latest, let code = try? BoxShareCode(version.shareCode) {
                    shareCard(version, code: code)
                } else if confirmedPlan != nil {
                    NavigationLink { management(.tracks) } label: {
                        Label("发布已核对课表，生成口令", systemImage: "square.and.arrow.up")
                    }.buttonStyle(DesignButtonStyle()).disabled(loading)
                }
                redeemCard
                channelCard
                ForEach(gateway.subscriptions.filter { $0.id != gateway.currentBox?.id }) { subscription in
                    ReviewCard {
                        Text(subscription.box.name).font(.headline)
                        Button("切换为主场馆") { subscribe(subscription.box) }
                            .frame(minHeight: 44).disabled(loading)
                    }
                }
            }
            .navigationTitle("同馆频道与课表秒传")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() }.disabled(loading) } }
            .onAppear {
                if schedule == nil && !refreshing {
                    triggerRefresh()
                }
            }
            .sheet(isPresented: $showsScanner) {
                NavigationStack {
                    BoxChannelScanner(onCode: { code in
                        showsScanner = false
                        load(code)
                    }, onFailure: {
                        showsScanner = false
                        failure = "相机暂时无法扫码。你可以粘贴口令或分享链接。"
                    })
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("扫描课表二维码")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { showsScanner = false } } }
                }
            }
        }
        .interactiveDismissDisabled(loading)
        .onDisappear { cancelInFlightTasks() }
        .onChange(of: incomingLink, initial: true) { _, route in
            guard let route else { return }
            incomingLink = nil
            start(route.link)
        }
    }

    private var latest: BoxWorkoutVersion? {
        schedule?.value.tracks.compactMap(\.latest).max { $0.createdAt < $1.createdAt }
    }

    private var redeemCard: some View {
        ReviewCard {
            Text("输入搭子口令或短链").font(.headline)
            TextField("6 位英文字母或数字", text: $input)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                .submitLabel(.go).onSubmit { load(input) }
            AdaptiveRow {
                Button("立即载入") { load(input) }.buttonStyle(DesignButtonStyle())
                    .disabled(loading || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button {
                    if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                        showsScanner = true
                    } else {
                        failure = "相机暂时无法扫码。你可以粘贴口令或分享链接。"
                    }
                } label: { Label("扫码", systemImage: "qrcode.viewfinder") }
                .buttonStyle(DesignButtonStyle(primary: false)).disabled(loading)
            }
            if loading { ProgressView("正在读取频道") }
        }
    }

    private var channelCard: some View {
        ReviewCard {
            Text("已订阅场馆").font(.headline)
            if let current = gateway.currentBox?.box {
                Text(current.name).font(.title3.bold())
                Text("\(current.city) · \(current.isLocal ? "本机频道" : "云频道")")
                    .font(.caption).foregroundStyle(.secondary)
                if schedule?.isCached == true { Text("离线 · 显示上次获取的课表").font(.footnote).foregroundStyle(.secondary) }
                if let latest {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(latest.trackName) · v\(latest.versionNumber)").font(.subheadline.bold())
                        Text(latest.authorNickname.map { "馆友 @\($0) 发布 · 已同步 \(latest.syncCount) 次" } ??
                             "已同步 \(latest.syncCount) 次").font(.caption)
                            .foregroundStyle(SlashWODColor.confirmed.color(for: scheme))
                        Text(latest.stages.map(\.text).joined(separator: " · ")).font(.footnote).lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 13))
                    Button("同步到今日待练") { load(latest.shareCode) }.buttonStyle(DesignButtonStyle()).disabled(loading)
                } else if refreshing {
                    ProgressView("正在读取今日课表")
                } else if schedule != nil {
                    Text("该场馆今天还没有发布课表。").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Button("重试读取今日课表") { triggerRefresh() }.frame(minHeight: 44).disabled(loading)
                }
                NavigationLink { management(.tracks) } label: {
                    Label("同日多班次 / 纠错版", systemImage: "rectangle.stack")
                }.buttonStyle(DesignButtonStyle(primary: false)).disabled(loading)
            } else {
                Text("订阅你常去的场馆，即可查看每天的班次课表。").font(.subheadline)
            }
            NavigationLink { management(.search) } label: {
                Label("搜索或新建 Box", systemImage: "magnifyingglass")
            }.frame(minHeight: 44).disabled(loading)
        }
    }

    private func shareCard(_ version: BoxWorkoutVersion, code: BoxShareCode) -> some View {
        let url = gateway.shareURL(for: .share(code))
        return VStack(alignment: .leading, spacing: 12) {
            Text("课表分享 · \(version.trackName)").font(.headline)
            AdaptiveRow {
                VStack(alignment: .leading, spacing: 5) {
                    Text("6 位\(code.isLocal ? "本机" : "云")口令").font(.caption)
                    Text(code.value).font(.system(.largeTitle, design: .monospaced).weight(.heavy))
                        .accessibilityLabel(code.value.map(String.init).joined(separator: " "))
                    Text("v\(version.versionNumber) · 已同步 \(version.syncCount) 次").font(.caption)
                }
                Spacer(minLength: 4)
                BoxChannelQRCode(url: url, size: 94)
            }
            if code.isLocal {
                Text("本机口令和二维码只能在这台设备领取。").font(.footnote)
            }
            AdaptiveRow {
                Button("复制口令与链接") {
                    UIPasteboard.general.string = "\(code.value)\n\(url.absoluteString)"
                    notice = "已复制口令与链接。"
                }.buttonStyle(.borderedProminent)
                ShareLink(item: url) { Label("分享链接", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(SlashWODColor.watchText.color(for: scheme))
        .background(SlashWODColor.watchBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 22))
    }

    private func management(_ tab: BoxSearchAndTrackView.Tab) -> some View {
        BoxSearchAndTrackView(gateway: gateway, confirmedPlan: confirmedPlan, calendar: calendar, initialTab: tab,
            onPublished: { sharedVersion = $0; notice = nil },
            onChanged: {
                if sharedVersion?.boxID != gateway.currentBox?.id { sharedVersion = nil }
                triggerRefresh()
            }, onImport: { version in
                cancelInFlightTasks()
                try onImport(version)
                dismiss()
            })
    }

    private func triggerRefresh() {
        refreshTask?.cancel()
        guard let current = gateway.currentBox?.box else {
            refreshID = nil
            refreshTask = nil
            refreshing = false
            schedule = nil
            return
        }
        let id = UUID()
        refreshID = id
        refreshing = true
        refreshTask = Task { await runRefresh(box: current, id: id) }
    }

    private func runRefresh(box current: BoxChannel, id: UUID) async {
        defer {
            if refreshID == id {
                refreshID = nil
                refreshTask = nil
                refreshing = false
            }
        }
        do {
            let value = try await gateway.daily(boxID: current.id, day: todayCalendarDay(Date(), calendar: calendar))
            guard !Task.isCancelled, refreshID == id, gateway.currentBox?.id == current.id else { return }
            schedule = value
            failure = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, refreshID == id, gateway.currentBox?.id == current.id else { return }
            failure = error.localizedDescription
        }
    }

    private func subscribe(_ box: BoxChannel) {
        do {
            try gateway.subscribe(to: box)
            invitedBox = nil
            sharedVersion = nil
            schedule = nil
            failure = nil
            triggerRefresh()
        } catch { failure = error.localizedDescription }
    }

    private func load(_ text: String) {
        guard !loading else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The copy button places the code and URL on separate lines.
        let candidates = text.split(whereSeparator: \.isNewline).map(String.init)
        let link = candidates.compactMap { URL(string: $0).flatMap(gateway.parseLink) }.first ??
            candidates.lazy.compactMap { try? BoxShareCode($0) }.first.map(BoxChannelLink.share)
        guard let link else { failure = BoxChannelError.invalidCode.localizedDescription; return }
        start(link)
    }

    private func start(_ link: BoxChannelLink) {
        request?.cancel()
        let id = UUID()
        requestID = id
        pendingImport = nil
        invitedBox = nil
        failure = nil
        notice = nil
        request = Task { await handle(link, id: id) }
    }

    private func handle(_ link: BoxChannelLink, id: UUID) async {
        defer {
            if requestID == id {
                requestID = nil
                request = nil
            }
        }
        do {
            switch link {
            case .share(let code):
                input = code.value
                let version = try await gateway.claim(code)
                try Task.checkCancellation()
                guard requestID == id else { return }
                pendingImport = version
                importVersion(version)
            case .invitation(let idValue):
                let box = try await gateway.box(id: idValue)
                try Task.checkCancellation()
                guard requestID == id else { return }
                invitedBox = box
            }
        } catch is CancellationError {
        } catch {
            if requestID == id { failure = error.localizedDescription }
        }
    }

    private func cancelInFlightTasks() {
        request?.cancel()
        requestID = nil
        request = nil
        refreshTask?.cancel()
        refreshID = nil
        refreshTask = nil
        refreshing = false
    }

    private func importVersion(_ version: BoxWorkoutVersion) {
        do {
            try onImport(version)
            pendingImport = nil
            cancelInFlightTasks()
            dismiss()
        } catch CaptureError.existingDraft {
            failure = "课表已取回。请先处理今日页的录入草稿，再存入待练。"
        } catch {
            failure = "课表已取回，保存到今日待练失败。请重试。"
        }
    }
}

struct BoxChannelQRCode: View {
    let url: URL
    let size: CGFloat

    var body: some View {
        if let image = Self.image(for: url) {
            Image(image, scale: 1, label: Text("分享二维码"))
                .interpolation(.none).resizable().scaledToFit()
                .frame(width: size, height: size).padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private static let context = CIContext()

    private static func image(for url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: .init(scaleX: 10, y: 10))
        return context.createCGImage(scaled, from: scaled.extent)
    }
}

private struct BoxChannelScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode, onFailure: onFailure) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
        let coordinator = context.coordinator
        controller.delegate = coordinator
        Task { @MainActor [weak controller, weak coordinator] in
            do { try controller?.startScanning() }
            catch { coordinator?.finish(with: nil) }
        }
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        let onFailure: () -> Void
        var finished = false

        init(onCode: @escaping (String) -> Void, onFailure: @escaping () -> Void) {
            self.onCode = onCode
            self.onFailure = onFailure
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let item) in addedItems {
                if let code = item.payloadStringValue {
                    dataScanner.stopScanning()
                    finish(with: code)
                    return
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(with: nil)
        }

        func finish(with code: String?) {
            guard !finished else { return }
            finished = true
            if let code { onCode(code) } else { onFailure() }
        }
    }
}
