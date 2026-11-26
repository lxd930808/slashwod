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
    let records: [TrainingRecord]
    let calendar: Calendar
    let onNewPlan: (CaptureRoute) -> Void
    let onActivated: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var category: BenchmarkWOD.Category?
    @State private var search = ""
    @State private var date = Date()
    @State private var addsPlan = false
    @State private var repeatsPlan: ConfirmedPlan?
    @State private var benchmark: BenchmarkWOD?
    @State private var history: BenchmarkWOD?
    @State private var failure: String?
    @State private var confirmation: String?
    @State private var scaling = WorkoutScaling.rx

    var body: some View {
        NavigationStack {
            ReviewPage {
                if let failure { ReviewNotice(failure) }
                if let confirmation { ReviewNotice(confirmation) }
                if addsPlan { schedulingForm }
                queue
                library
            }
            .navigationTitle("待练排期与经典库")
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
            .sheet(item: $benchmark) { item in
                benchmarkActions(item)
            }
            .sheet(item: $history) { item in
                NavigationStack {
                    ReviewPage {
                        ForEach(BenchmarkWODCatalog.history(for: item, in: records).records, id: \.id) { record in
                            ReviewCard {
                                Text(record.startedAt, format: .dateTime.year().month().day())
                                Text(record.wodScore?.formattedText ?? "未录入结构化成绩").foregroundStyle(.secondary)
                            }
                        }
                    }.navigationTitle("\(item.name) · 历史成绩")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { history = nil } } }
                }.presentationDetents([.medium, .large])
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
                    guard coordinator.draft == nil else { throw CaptureError.existingDraft }
                    try coordinator.begin(on: today, scheduledDay: scheduledDay)
                    onNewPlan(CaptureRoute(scheduledDay: scheduledDay))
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
                Text("暂无待练课表。可排入经典库里的训练或录入新课表。").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(coordinator.queuedPlans, id: \.id) { plan in
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(ReviewText.day(plan.effectiveScheduledDay)) · \(todayPlanTitle(plan))").font(.subheadline.bold())
                    Text(plan.content.effectiveStages.filter { !$0.isWarmup }.map(\.text).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    Button("设为今日待练") {
                        run {
                            try coordinator.activateQueuedPlan(id: plan.id, today: todayCalendarDay(Date(), calendar: calendar))
                            onActivated()
                            dismiss()
                        }
                    }.frame(minHeight: 44)
                }
            }
        }
    }

    private var library: some View {
        Group {
            Text("经典 Benchmark WOD").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            TextField("搜索课表或动作", text: $search).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                .autocorrectionDisabled()
            Picker("经典课表分类", selection: $category) {
                Text("全部").tag(nil as BenchmarkWOD.Category?)
                ForEach(BenchmarkWOD.Category.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }.pickerStyle(.segmented).frame(minHeight: 44)
            let results = BenchmarkWODCatalog.search(search, category: category)
            if results.isEmpty { Text("没有符合条件的经典课表").font(.subheadline).foregroundStyle(.secondary) }
            ForEach(results) { item in
                libraryCard(item, results: BenchmarkWODCatalog.history(for: item, in: records))
            }
        }
    }

    private func libraryCard(_ item: BenchmarkWOD, results: BenchmarkWODCatalog.History) -> some View {
        ReviewCard {
            AdaptiveRow {
                Text(item.name).font(.title3.bold())
                Text(item.timer.todayLabel).font(.caption.bold()).foregroundStyle(.secondary)
            }
            if let best = results.bestSummary {
                Label("个人最佳 \(best)", systemImage: "trophy.fill").font(.caption.bold())
                    .foregroundStyle(SlashWODColor.attention.color(for: scheme))
            }
            Text(item.rxText).font(.subheadline)
            AdaptiveRow {
                if !results.records.isEmpty {
                    Button("历史成绩（\(results.records.count) 次）") { history = item }.frame(minHeight: 44)
                }
                Button(results.records.isEmpty ? "载入挑战" : "再练一次") {
                    scaling = .rx
                    benchmark = item
                }.frame(minHeight: 44).font(.subheadline.bold())
            }
        }
    }

    private func benchmarkActions(_ item: BenchmarkWOD) -> some View {
        ReviewPage {
            Text(item.name).font(.title2.bold())
            Text(item.timer.todayLabel).font(.subheadline).foregroundStyle(.secondary)
            Picker("课表档位", selection: $scaling) {
                Text("Rx").tag(WorkoutScaling.rx)
                Text("Scaled").tag(WorkoutScaling.scaled)
            }.pickerStyle(.segmented).frame(minHeight: 44)
            Text(scaling == .rx ? item.rxText : item.scaledText).font(.subheadline)
            if let failure { ReviewNotice(failure) }
            Button("设为今日待练") { schedule(item, tomorrow: false) }.buttonStyle(DesignButtonStyle())
            Button("加入明日排期") { schedule(item, tomorrow: true) }.buttonStyle(DesignButtonStyle(primary: false))
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func schedule(_ item: BenchmarkWOD, tomorrow: Bool) {
        run {
            let now = Date()
            let today = try todayCalendarDay(now, calendar: calendar)
            let date = tomorrow ? calendar.date(byAdding: .day, value: 1, to: now) ?? now : now
            let day = try todayCalendarDay(date, calendar: calendar)
            let plan = try item.plan(enteredOn: today, scheduledDay: day, scaling: scaling)
            try coordinator.schedule(plan, on: day, today: today)
            benchmark = nil
            if tomorrow { confirmation = "\(item.name) 已加入明日排期。" }
            else { onActivated(); dismiss() }
        }
    }

    private func run(_ action: () throws -> Void) {
        do {
            try action()
            failure = nil
        } catch CaptureError.existingDraft {
            failure = "已有录入草稿。请先回到今日页继续处理。"
        } catch {
            failure = "排期未能保存，原有课表仍保留。"
        }
    }
}
