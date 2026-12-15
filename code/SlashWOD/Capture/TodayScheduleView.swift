import Foundation
import SlashWODCore
import SlashWODUI
import SwiftUI

func todayCalendarDay(_ date: Date, calendar: Calendar) throws -> CalendarDay {
    try CalendarDay(date: date, calendar: calendar)
}

func todayPlanTitle(_ plan: ConfirmedPlan) -> String {
    if let box = plan.boxReference { return box.trackName }
    let stages = plan.content.effectiveStages.filter { !$0.isWarmup }
    if stages.count == 1, let stage = stages.first, stage.id.hasPrefix("benchmark-") { return stage.title }
    let firstLine = stages.first?.text.split(whereSeparator: \.isNewline).first.map(String.init)
    guard let firstLine else { return "训练课表" }
    return firstLine.count > 18 ? String(firstLine.prefix(18)) + "…" : firstLine
}

struct TodayScheduleView: View {
    @ObservedObject var coordinator: CaptureCoordinator
    let calendar: Calendar
    let onNewPlan: (CaptureRoute) -> Void
    let onActivated: () -> Void
    var onDeleted: (PlanID) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var date = Date()
    @State private var addsPlan = false
    @State private var repeatsPlan: ConfirmedPlan?
    @State private var pendingDeletion: ConfirmedPlan?
    @State private var failure: String?
    @State private var confirmation: String?

    var body: some View {
        NavigationStack {
            ReviewPage {
                if let failure { ReviewNotice(failure) }
                if let confirmation { ReviewNotice(confirmation) }
                if addsPlan { schedulingForm }
                queue
            }
            .navigationTitle("待练排期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("今日") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("排新课表", systemImage: "plus") {
                        date = Date()
                        repeatsPlan = nil
                        addsPlan.toggle()
                    }.labelStyle(.iconOnly)
                }
            }
            .confirmationDialog(
                pendingDeletion.map { "删除 \(ReviewText.day($0.effectiveScheduledDay)) 的排期课表？" } ?? "删除这条排期课表？",
                isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                titleVisibility: .visible
            ) {
                if let plan = pendingDeletion {
                    Button("删除排期", role: .destructive) {
                        pendingDeletion = nil
                        run(fallback: "排期未能删除，原有课表仍保留。") {
                            try coordinator.removeQueuedPlan(id: plan.id)
                            confirmation = "已删除 \(ReviewText.day(plan.effectiveScheduledDay)) 排期。"
                            onDeleted(plan.id)
                        }
                    }
                }
            }

        }
    }

    private var schedulingForm: some View {
        ReviewCard {
            let now = Date()
            let earliest = repeatsPlan == nil ? now : calendar.date(byAdding: .day, value: 1, to: now) ?? now
            DatePicker("课表排期", selection: $date, in: calendar.startOfDay(for: earliest)..., displayedComponents: .date)
                .frame(minHeight: 44)
            Button(repeatsPlan == nil ? "录入课表" : "加入排期") {
                run {
                    let today = try todayCalendarDay(Date(), calendar: calendar)
                    let day = try todayCalendarDay(date, calendar: calendar)
                    if let repeatsPlan {
                        try coordinator.schedule(repeatsPlan, on: day, today: today)
                        confirmation = "已加入 \(ReviewText.day(day)) 排期。"
                        self.repeatsPlan = nil
                        addsPlan = false
                        return
                    }
                    let scheduledDay = day == today ? nil : day
                    try coordinator.discardDraftIfEmpty()
                    try coordinator.begin(on: today, scheduledDay: scheduledDay)
                    onNewPlan(CaptureRoute())
                }
            }.buttonStyle(DesignButtonStyle())
        }
    }

    private var queue: some View {
        ReviewCard {
            Text("待练排期（\(coordinator.queuedPlans.count + (coordinator.pendingPlan == nil ? 0 : 1)) 份）")
                .font(.headline).accessibilityAddTraits(.isHeader)
            if let plan = coordinator.pendingPlan {
                VStack(alignment: .leading, spacing: 5) {
                    Text(plan.watchSync == .acknowledged(version: plan.version) ? "当前激活 · Watch 已同步" : "当前激活")
                        .font(.caption.bold()).foregroundStyle(SlashWODColor.confirmed.color(for: scheme))
                    Text(todayPlanTitle(plan)).font(.headline)
                    Text(plan.content.effectiveStages.filter { !$0.isWarmup }.map(\.text).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    AdaptiveRow {
                        Button("返回今日课表") { onActivated(); dismiss() }.frame(minHeight: 44)
                        Button("再排一天") {
                            date = calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                            repeatsPlan = plan
                            addsPlan = true
                        }.frame(minHeight: 44)
                    }
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(SlashWODColor.confirmed.color(for: scheme).opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            }
            if coordinator.pendingPlan == nil, coordinator.queuedPlans.isEmpty {
                Text("暂无待练课表。可录入新课表。").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(coordinator.queuedPlans, id: \.id) { plan in
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(ReviewText.day(plan.effectiveScheduledDay)) · \(todayPlanTitle(plan))").font(.subheadline.bold())
                    Text(plan.content.effectiveStages.filter { !$0.isWarmup }.map(\.text).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    AdaptiveRow {
                        Button("设为今日待练") {
                            run {
                                try coordinator.activateQueuedPlan(id: plan.id, today: todayCalendarDay(Date(), calendar: calendar))
                                onActivated()
                                dismiss()
                            }
                        }.frame(minHeight: 44)
                        Button("删除排期", role: .destructive) {
                            pendingDeletion = plan
                        }.frame(minHeight: 44)
                    }
                }
            }
        }
    }

    private func run(fallback: String = "排期未能保存，原有课表仍保留。", _ action: () throws -> Void) {
        do {
            try action()
            failure = nil
        } catch CaptureError.existingDraft {
            failure = "已有录入草稿。请先回到今日页继续处理。"
        } catch CaptureError.workoutActive {
            failure = "训练进行中，暂时不能修改排期。"
        } catch CaptureError.unavailablePlan {
            failure = "该排期已不在列表中。"
        } catch {
            failure = fallback
        }
    }
}
