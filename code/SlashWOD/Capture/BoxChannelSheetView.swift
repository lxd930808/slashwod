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
                services: services, onPublished: { sharedVersion = $0 }, onImport: { version, day in
                    importVersion(version, day: day)
                }, onShare: { sharePreview = $0 }, extraContent: { channelExtras })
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
            Button("替换今日课表", role: .destructive) {
                if let conflict { saveImport(conflict, day: nil, resolution: .replace) }
            }
            Button("追加到今日课表末尾") {
                if let conflict { saveImport(conflict, day: nil, resolution: .appendStages) }
            }
            Button("取消", role: .cancel) { conflict = nil }
        }
        .interactiveDismissDisabled(loading)
        .onDisappear { cancelInFlightTasks() }
        .onChange(of: incomingLink, initial: true) { _, route in
            guard let route else { return }
            incomingLink = nil
            start(route.link)
        }
    }

    private var channelExtras: some View {
        Group {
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
                    Button("订阅此场馆") { subscribe(invitedBox) }.buttonStyle(DesignButtonStyle()).disabled(loading)
                }
            }
            if let version = sharedVersion, let code = try? BoxShareCode(version.shareCode) {
                shareCard(version, code: code)
            }
            redeemCard
            ForEach(gateway.subscriptions.filter { $0.id != gateway.currentBox?.id }) { subscription in
                ReviewCard {
                    Text(subscription.box.name).font(.headline)
                    Button("切换为主场馆") { subscribe(subscription.box) }.frame(minHeight: 44).disabled(loading)
                }
            }
        }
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

    private func subscribe(_ box: BoxChannel) {
        do {
            try gateway.subscribe(to: box)
            invitedBox = nil
            sharedVersion = nil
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
            if requestID == id { failure = error.localizedDescription }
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
