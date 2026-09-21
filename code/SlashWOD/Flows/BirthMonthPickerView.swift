import SwiftUI
import SlashWODCore
import SlashWODUI

struct BirthMonthPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: BirthMonthSelection
    let use: (String) -> Void
    init(initial: YearMonth?, use: @escaping (String) -> Void) {
        _selection = State(initialValue: BirthMonthSelection(initial)); self.use = use
    }
    private var yearGroups: [Int] {
        let current = min(99, max(0, Calendar(identifier: .gregorian).component(.year, from: Date()) / 100))
        return Array((0...current).reversed()) + (current < 99 ? Array((current + 1)...99) : [])
    }
    private var yearLabel: String { selection.year.map { String($0) + "年" } ?? "选择年份" }
    private var monthLabel: String { selection.month.map { String($0) + "月" } ?? "选择月份" }
    var body: some View {
        NavigationStack {
            ReviewPage {
                Text("仅选择年与月，可以不填。")
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading) {
                        Text("年").font(.headline)
                        // 沿用 YearMonth 的 1...9999，按百年分组，避免铺开近万行；没有产品年龄限制。
                        Menu(yearLabel) {
                            ForEach(yearGroups, id: \.self) { group in
                                Menu(String(max(1, group * 100)) + "–" + String(min(9999, group * 100 + 99))) {
                                    ForEach((max(1, group * 100)...min(9999, group * 100 + 99)).reversed(), id: \.self) { year in
                                        Button(String(year) + "年") { selection.year = year }
                                    }
                                }
                            }
                        }.frame(minHeight: 44).accessibilityLabel("年").accessibilityValue(selection.year.map(String.init) ?? "未选择")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading) {
                        Text("月").font(.headline)
                        Menu(monthLabel) {
                            ForEach(1...12, id: \.self) { month in Button("\(month)月") { selection.month = month } }
                        }.frame(minHeight: 44).accessibilityLabel("月").accessibilityValue(selection.month.map(String.init) ?? "未选择")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(selection.draftText ?? "尚未选择完整年月")
                Text("选择后先返回个人资料页核对，点击个人资料「完成」才保存。")
                Text("「不填」会清空这项草稿；取消则保留进入前的内容。")
                Button("使用所选年月") {
                    guard let text = selection.draftText else { return }
                    use(text); dismiss()
                }.buttonStyle(CapturePrimaryButton()).disabled(selection.value == nil)
                Button("不填") { use(""); dismiss() }
                Button("取消") { dismiss() }
            }.navigationTitle("出生年月")
        }
    }
}
