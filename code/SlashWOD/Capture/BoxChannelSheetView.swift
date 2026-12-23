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
    let services: CaptureServices
    let onImport: (BoxWorkoutVersion, CalendarDay?, PlanImportResolution) throws -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var sharedVersion: BoxWorkoutVersion?
    @State private var sharePreview: BoxWorkoutVersion?
    @State private var pendingImport: BoxWorkoutVersion?
    @State private var conflict: BoxWorkoutVersion?
    @State private var showsConflict = false
    @State private var invitedBox: BoxChannel?
    @State private var showsSearch = false
    @State private var pendingRemoval: BoxChannel?
    @State private var input = ""
    @State private var failure: String?
    @State private var notice: String?
    @State private var request: Task<Void, Never>?
    @State private var requestID: UUID?
    @State private var showsScanner = false

    private var loading: Bool { request != nil }

    var body: some View {
        NavigationStack {
            BoxSearchAndTrackView(gateway: gateway, confirmedPlan: confirmedPlan, calendar: calendar,
                services: services, showsSearch: $showsSearch,
                onPublished: { sharedVersion = $0 }, onImport: { version, day in
                    importVersion(version, day: day)
                }, onShare: { sharePreview = $0 }, onBoxRemoved: { removedBox, deletedLocally in
                    if sharedVersion?.boxID == removedBox.id { sharedVersion = nil }
                    if invitedBox?.id == removedBox.id { invitedBox = nil }
                    notice = deletedLocally
                        ? "已删除本机场馆「\(removedBox.name)」。"
                        : "已退出场馆「\(removedBox.name)」。"
                }, topContent: { linkBanners }, extraContent: { channelExtras })
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() }.disabled(loading) } }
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
        .sheet(item: $sharePreview) { version in
            if let code = try? BoxShareCode(version.shareCode) {
                ReviewPage { shareCard(version, code: code) }
                    .presentationDetents([.medium, .large])
            }
        }
        .confirmationDialog("今日已有待练课表", isPresented: $showsConflict, titleVisibility: .visible) {
            Button("追加到今日课表末尾") {
                if let conflict { saveImport(conflict, day: nil, resolution: .appendStages) }
            }
            Button("替换今日课表", role: .destructive) {
                if let conflict { saveImport(conflict, day: nil, resolution: .replace) }
            }
            Button("取消", role: .cancel) { conflict = nil }
        } message: {
            if let conflict { Text("载入「\(conflict.trackName)」时，追加会保留已有分段，替换会移除原课表。") }
        }
        .confirmationDialog(
            pendingRemoval.map { gateway.canDeleteLocally($0) ? "删除本机场馆「\($0.name)」？" : "退出场馆「\($0.name)」？" } ?? "",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            if let box = pendingRemoval {
                Button(gateway.canDeleteLocally(box) ? "删除场馆" : "退出场馆", role: .destructive) {
                    pendingRemoval = nil
                    remove(box)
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
        .interactiveDismissDisabled(loading)
        .onDisappear { cancelInFlightTasks() }
        .onChange(of: incomingLink, initial: true) { _, route in
            guard let route else { return }
            incomingLink = nil
            showsSearch = false
            start(route.link)
        }
    }

    private var linkBanners: some View {
        Group {
            if loading { ProgressView("正在读取场馆或课表链接") }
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
                    CaptureHeading("场馆邀请")
                    Text(invitedBox.name).font(.headline)
                    Text("\(invitedBox.city) · \(invitedBox.isLocal ? "本机场馆" : "云端频道")")
                        .font(.caption).foregroundStyle(.secondary)
                    AdaptiveRow {
                        Button("加入并订阅此场馆") { subscribe(invitedBox) }
                            .buttonStyle(DesignButtonStyle()).disabled(loading)
                        Button("忽略") { self.invitedBox = nil }
                            .buttonStyle(DesignButtonStyle(primary: false)).disabled(loading)
                    }
                }
            }
        }
    }

    private var channelExtras: some View {
        Group {
            if let version = sharedVersion, let code = try? BoxShareCode(version.shareCode) {
                shareCard(version, code: code)
            }
            redeemCard
            ForEach(gateway.subscriptions.filter { $0.id != gateway.currentBox?.id }) { subscription in
                ReviewCard {
                    Text(subscription.box.name).font(.headline)
                    Text("\(subscription.box.city) · \(subscription.box.isLocal ? "仅本机" : "云端频道")")
                        .font(.caption).foregroundStyle(.secondary)
                    AdaptiveRow {
                        Button("切换为主场馆") { subscribe(subscription.box) }.frame(minHeight: 44).disabled(loading)
                        Button(gateway.canDeleteLocally(subscription.box) ? "删除场馆" : "退出场馆", role: .destructive) {
                            pendingRemoval = subscription.box
                        }.frame(minHeight: 44).disabled(loading)
                    }
                }
            }
        }
    }

    private var redeemCard: some View {
        ReviewCard {
            CaptureHeading("输入搭子口令或短链")
            TextField("6 位英文字母或数字", text: $input)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .textFieldStyle(.plain).font(.body.monospaced()).padding(.horizontal, 14).frame(minHeight: 48)
                .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 14))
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

    private func shareCard(_ version: BoxWorkoutVersion, code: BoxShareCode) -> some View {
        let url = gateway.shareURL(for: .share(code))
        return V3HeroCard {
            CaptureHeading("课表分享 · \(version.trackName)")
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
        .environment(\.colorScheme, .dark)
    }

    private func subscribe(_ box: BoxChannel) {
        do {
            try gateway.subscribe(to: box)
            invitedBox = nil
            sharedVersion = nil
            failure = nil
            notice = "已切换到「\(box.name)」。"
        } catch { failure = error.localizedDescription }
    }

    private func remove(_ box: BoxChannel) {
        do {
            if gateway.canDeleteLocally(box) {
                try gateway.deleteLocalBox(id: box.id)
                notice = "已删除本机场馆「\(box.name)」。"
            } else {
                try gateway.unsubscribe(boxID: box.id)
                notice = "已退出场馆「\(box.name)」。"
            }
            if sharedVersion?.boxID == box.id { sharedVersion = nil }
            if invitedBox?.id == box.id { invitedBox = nil }
            failure = nil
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
            if requestID == id {
                if case .invitation(let idValue) = link,
                   idValue.hasPrefix("local-"),
                   (error as? BoxChannelError) == .notFound {
                    failure = gateway.isCloudConfigured
                        ? "这是另一台设备的本机场馆链接，未同步到云端，无法在这台手机加入。请对方创建云端场馆后再分享邀请。"
                        : "这是另一台设备的本机场馆链接，无法跨设备加入；当前安装包未连接云端同馆服务，暂不支持跨手机加入场馆。"
                } else {
                    failure = error.localizedDescription
                }
            }
        }
    }

    private func cancelInFlightTasks() {
        request?.cancel()
        requestID = nil
        request = nil
    }

    private func importVersion(_ version: BoxWorkoutVersion, day: CalendarDay? = nil) {
        let today = try? todayCalendarDay(.now, calendar: calendar)
        if day == nil || day == today, let current = services.coordinator.pendingPlan,
           current.effectiveScheduledDay == today {
            conflict = version
            showsConflict = true
        } else {
            saveImport(version, day: day, resolution: .replace)
        }
    }

    private func saveImport(_ version: BoxWorkoutVersion, day: CalendarDay?, resolution: PlanImportResolution) {
        do {
            try onImport(version, day, resolution)
            pendingImport = nil
            conflict = nil
            cancelInFlightTasks()
            dismiss()
        } catch CaptureError.existingDraft {
            failure = "课表已取回。请先处理今日页的录入草稿，再存入待练。"
        } catch {
            failure = "保存待练课表失败，请重试。"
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
