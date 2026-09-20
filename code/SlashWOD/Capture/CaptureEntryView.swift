import SlashWODCore
import SlashWODUI
import SwiftUI

/// 仅提供本任务体验入口；不实现 T14 待练展示与复盘。
struct CaptureEntryView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var services: CaptureServices?
    @State private var failure: String?
    @State private var presenting = false
    @State private var existing = false
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let services {
                    Button("录入训练") { open(services, editing: false) }.buttonStyle(CapturePrimaryButton())
                    if services.coordinator.pendingPlan != nil {
                        Button("编辑待练课表") { open(services, editing: true) }.frame(minHeight: 44)
                    }
                    if let notice = services.configurationNotice { Text(notice).font(.footnote) }
                }
                if let failure {
                    Text(failure).foregroundStyle(SlashWODColor.attention.color(for: scheme))
                    Button("重试打开") { load() }
                }
            }
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SlashWODColor.background.color(for: scheme))
            .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
            .navigationTitle("今日")
        }
        .task { if services == nil { load() } }
        .sheet(isPresented: $presenting) {
            if let services { CaptureFlowView(model: services.coordinator, hasExistingDraft: existing) }
        }
    }
    private func load() {
        do { services = try CaptureServices(); failure = nil }
        catch { failure = "本机资料未能打开，请重试；不会清空原有资料。" }
    }
    private func open(_ services: CaptureServices, editing: Bool) {
        do {
            existing = services.coordinator.draft != nil
            if !existing {
                let day = Calendar.current.dateComponents([.year, .month, .day], from: Date())
                try services.coordinator.begin(on: CalendarDay(year: day.year!, month: day.month!, day: day.day!), editing: editing)
            } else { services.coordinator.showCapture() }
            presenting = true
        } catch { failure = "草稿未能保存，请重试。" }
    }
}
