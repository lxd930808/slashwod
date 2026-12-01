#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

/// 描述与补记共用网络状态／授权界面；只由用户进入本页或点击重试触发，无网络恢复自动重试。
public struct AbilityTextParsingView: View {
    @Environment(\.colorScheme) private var scheme
    let sources: [AbilityTextSource]
    let catalog: MovementCatalog
    let original: AbilityProfile
    let enteredOn: CalendarDay
    let fromNotes: Bool
    let gateway: any AIGateway
    @ObservedObject private var settings: SettingsCoordinator
    private let save: (AbilityProfile) throws -> Void
    private let skip: () -> Void
    @State private var requestID: AIRequestID?
    @State private var generation: UUID?
    @State private var hasStarted = false
    @State private var parsing = false
    @State private var failure: String?
    @State private var candidates: [AbilityTextCandidate]?
    @State private var omittedCount = 0
    @State private var usedLocal = false

    public init(sources: [AbilityTextSource], catalog: MovementCatalog, original: AbilityProfile,
                enteredOn: CalendarDay, fromNotes: Bool = false, gateway: any AIGateway,
                settings: SettingsCoordinator, save: @escaping (AbilityProfile) throws -> Void,
                skip: @escaping () -> Void) {
        self.sources = sources; self.catalog = catalog; self.original = original
        self.enteredOn = enteredOn; self.fromNotes = fromNotes; self.gateway = gateway
        _settings = ObservedObject(wrappedValue: settings); self.save = save; self.skip = skip
    }
    private var authorized: Bool {
        settings.isEnabled && settings.consent.abilityParsing && !settings.needsServiceConfirmation
    }
    public var body: some View {
        ReviewPage {
            if fromNotes { Label("补记已保存", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(SlashWODColor.confirmed.color(for: scheme)) }
            ReviewCard {
                DesignSectionTitle("本次解析文字")
                ForEach(sources, id: \.id) { Text($0.text).font(.subheadline).textSelection(.enabled) }
                if sources.isEmpty { Text("没有选中非空补记，可返回选择或手动补充能力。") }
            }
            if parsing {
                ProgressView("DeepSeek AI 正在解析能力…").frame(maxWidth: .infinity).padding()
                Button("取消解析") { cancel(); failure = "解析已取消，文字仍保留。" }.frame(minHeight: 44)
            } else {
                if let failure { ReviewNotice(failure) }
                if !settings.consent.abilityParsing || settings.needsServiceConfirmation {
                    ReviewCard {
                        DesignSectionTitle("用 AI 解析这段文字？")
                        Text("只发送上面这段文字和公开动作目录。").font(.subheadline)
                        AdaptiveRow {
                            Text("留存期限尚未查明 ·").foregroundStyle(.secondary)
                            NavigationLink("详情") { AIDataDisclosureView() }
                        }.font(.footnote)
                        Button("同意并解析") {
                            do { try settings.setConsent(.abilityParsing, to: true); start() }
                            catch { failure = "授权选择未能保存，请重试；尚未发送文字。" }
                        }.buttonStyle(DesignButtonStyle()).disabled(!settings.isEnabled || sources.isEmpty)
                    }
                } else {
                    Button(failure == nil ? "使用DeepSeek AI 解析" : "重试 AI 解析") { start() }
                        .buttonStyle(DesignButtonStyle()).disabled(!authorized || sources.isEmpty)
                }
                if !settings.isEnabled { ReviewNotice("AI 已暂停，可用本机提取或手动填写。") }
                Button("仅在本机提取") {
                    cancel(); usedLocal = true; omittedCount = 0; candidates = LocalAbilityTextParser(catalog: catalog).parse(sources)
                }.buttonStyle(DesignButtonStyle(primary: false)).disabled(sources.isEmpty)
                Button("手动填写") { cancel(); usedLocal = true; omittedCount = 0; candidates = [] }.frame(minHeight: 44)
            }
            Text("核对确认后才会写入能力档案。").font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("解析能力")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        #endif
        .onAppear {
            guard !hasStarted else { return }
            hasStarted = true
            if authorized { start() }
        }
        .onDisappear { cancel() }
        .onChange(of: settings.isEnabled) { _, enabled in if !enabled { cancel() } }
        .onChange(of: settings.consent.abilityParsing) { _, enabled in if !enabled { cancel() } }
        .onChange(of: settings.needsServiceConfirmation) { _, needed in if needed { cancel() } }
        .navigationDestination(isPresented: Binding(get: { candidates != nil }, set: { if !$0 { candidates = nil } })) {
            if let candidates {
                AbilityTextReviewView(sources: sources, candidates: candidates, catalog: catalog,
                    original: original, enteredOn: enteredOn, fromNotes: fromNotes, usedAI: !usedLocal, omittedCount: omittedCount,
                    save: save, skip: skip)
            }
        }
    }
    private func start() {
        guard authorized, !parsing else { return }
        cancel(); failure = nil; parsing = true; usedLocal = false
        let token = UUID(); generation = token
        let id = gateway.parseAbilities(sources: sources) { result in
            guard generation == token else { return }
            parsing = false; generation = nil; requestID = nil
            switch result {
            case .success(let value): omittedCount = value.omittedCount; candidates = value.candidates
            case .failure(let reason): failure = reason.message + "。文字已保留，可重试或手动核对。"
            }
        }
        // 未配置等错误可同步回调，不能把已结束的请求重新标为进行中。
        if generation == token { requestID = id }
    }
    private func cancel() {
        generation = nil; parsing = false
        if let requestID { gateway.cancel(requestID) }
        requestID = nil
    }
}
#endif
