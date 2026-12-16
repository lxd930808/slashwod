#if os(iOS) || os(macOS)
import ImageIO
import SlashWODCore
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

enum PosterTheme: String, CaseIterable, Identifiable {
    case dark = "竞技深色"
    case warm = "暖白"
    var id: Self { self }
    var scheme: ColorScheme { self == .dark ? .dark : .light }
}

enum StickerStyle: String, CaseIterable, Identifiable {
    case glass = "磨砂暗底"
    case light = "纯白亮卡"
    case orange = "暖橙竞技"
    var id: Self { self }

    var fill: Color {
        switch self {
        case .glass: SlashWODColor.watchBackground.color(for: .dark).opacity(0.83)
        case .light: SlashWODColor.card.color(for: .light).opacity(0.96)
        case .orange: SlashWODColor.accent.color(for: .light).opacity(0.96)
        }
    }

    var ink: Color {
        SlashWODColor.textPrimary.color(for: self == .light ? .light : .dark)
    }

    var accent: Color {
        switch self {
        case .glass: SlashWODColor.accent.color(for: .dark)
        case .light: SlashWODColor.accent.color(for: .light)
        case .orange: SlashWODColor.watchText.color(for: .dark)
        }
    }
}

enum StickerPosition: String, CaseIterable, Identifiable {
    case top = "顶部"
    case bottom = "底部"
    var id: Self { self }
}

struct StickerOptions {
    var style: StickerStyle = .glass
    var showHeartRate = true
    var showPR = true
    var showVenue = true
}

struct ShareArtworkData {
    let score: String
    let splits: String?
    let scoreLabel: String
    let course: String?
    let venue: String?
    let date: String
    let hasHeartRate: Bool
    let peak: String
    let energy: String
    let load: String
    let highlight: PRHighlight?
    let heartRate: HeartRateReview?
    let bounds: ClosedRange<Date>?

    init(record: TrainingRecord) {
        let stages = record.startSnapshot.content.effectiveStages.filter { !$0.isWarmup }
        let scoredStage = record.wodScore.flatMap { record.scoredWODStage(for: $0) }
        let courseStage = scoredStage ?? stages.first(where: { $0.partRole == .wod }) ?? stages.first
        course = courseStage?.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        venue = record.startSnapshot.boxReference?.boxName
        date = record.startedAt.formatted(.dateTime.year().month().day())
        highlight = record.prHighlights.first

        if let wodScore = record.wodScore {
            let type: String
            switch wodScore.value {
            case .amrap(let rounds, let reps): score = "\(rounds)R + \(reps)"; type = "AMRAP"
            case .forTime(let seconds): score = ReviewText.duration(TimeInterval(seconds)); type = "FOR TIME"
            case .timeCapped(let cap, let reps, _): score = "\(reps) 次"; type = "CAP \(ReviewText.duration(TimeInterval(cap)))"
            case .emom(let complete, let total, _): score = "\(complete)/\(total) 轮"; type = "EMOM"
            }
            let name = TrainingHistorySearch.wodName(in: record)
            scoreLabel = [type, wodScore.scaling.label, name == course ? nil : name].compactMap { $0 }.joined(separator: " · ")
        } else {
            let hasActive = record.segments.contains { $0.kind == .active }
            score = hasActive ? ReviewText.duration(record.activeWorkoutDuration) : "—"
            scoreLabel = hasActive ? (record.conclusion.isInterrupted ? "已记录的运动时长" : "有效运动时长") : "训练记录"
        }

        let active = record.segments.filter { $0.kind == .active }
        let times = active.prefix(3).map { segment in
            let duration = segment.totalDuration(excluding: record.pauses)
            return "\(ReviewText.part(segment.part)) \(ReviewText.duration(duration))"
        }
        splits = times.isEmpty ? nil : times.joined(separator: " · ") + (active.count > 3 ? " …" : "")

        let heartRate = try? TrainingStatistics.heartRate(for: record)
        self.heartRate = heartRate
        bounds = record.startedAt < record.recordedThrough ? record.startedAt...record.recordedThrough : nil
        if case .available(_, let maximum, _)? = heartRate?.summary {
            hasHeartRate = true
            peak = maximum.value.formatted(.number.precision(.fractionLength(0))) + " bpm"
        } else {
            hasHeartRate = heartRate?.runs.isEmpty == false || record.heartRateLoad?.result?.total != nil
            peak = "—"
        }
        if let kcal = record.activeEnergy.kilocalories {
            energy = ReviewText.kilocalories(kcal) + " kcal"
        } else { energy = "—" }
        if let total = record.heartRateLoad?.result?.total {
            load = total.formatted(.number.precision(.fractionLength(0))) + " AU"
        } else { load = "—" }
    }
}

@MainActor enum PosterAndStickerRenderer {
    static let scale: CGFloat = 3

    static func poster(_ data: ShareArtworkData, theme: PosterTheme, showVenue: Bool, showHeartRate: Bool = true) -> CGImage? {
        render(WorkoutPosterArtwork(data: data, theme: theme, showVenue: showVenue, showHeartRate: showHeartRate), opaque: true)
    }

    static func sticker(_ data: ShareArtworkData, options: StickerOptions) -> CGImage? {
        render(WorkoutStickerArtwork(data: data, options: options), opaque: false)
    }

    static func composite(_ data: ShareArtworkData, options: StickerOptions, position: StickerPosition,
                          source: StickerPhotoSource) -> CGImage? {
        render(StickerPhotoArtwork(data: data, options: options, position: position, source: source), opaque: true)
    }

    static func pngData(_ image: CGImage) -> Data? {
        #if os(iOS)
        return UIImage(cgImage: image).pngData()
        #else
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
        #endif
    }

    private static func render(_ artwork: some View, opaque: Bool) -> CGImage? {
        let renderer = ImageRenderer(content: artwork.environment(\.dynamicTypeSize, .medium))
        renderer.scale = scale
        renderer.isOpaque = opaque
        return renderer.cgImage
    }
}

struct WorkoutPosterArtwork: View {
    static let size = CGSize(width: 360, height: 640)
    let data: ShareArtworkData
    let theme: PosterTheme
    let showVenue: Bool
    var showHeartRate = true

    var body: some View {
        let scheme = theme.scheme
        let ink = SlashWODColor.textPrimary.color(for: scheme)
        let accent = SlashWODColor.accent.color(for: scheme)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("SlashWOD").font(.system(size: 21, weight: .black, design: .rounded))
                Spacer()
                Text(data.date).font(.system(size: 12, weight: .semibold, design: .monospaced))
            }
            Capsule().fill(accent).frame(width: 48, height: 5)
            Spacer(minLength: 5)
            Text(data.scoreLabel).font(.system(size: 14, weight: .bold, design: .monospaced))
                .lineLimit(2).foregroundStyle(accent)
            Text(data.score).font(.system(size: 68, weight: .black, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.28)
                .accessibilityLabel(data.score)
            if let highlight = data.highlight {
                TrainingPRBadge(highlight: highlight).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let course = data.course, !course.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("课表摘要").font(.system(size: 11, weight: .bold)).foregroundStyle(accent)
                    Text(course).font(.system(size: 15, weight: .semibold)).lineLimit(3)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let splits = data.splits {
                Text(splits).font(.system(size: 14, weight: .bold, design: .monospaced)).lineLimit(2)
            }
            if showHeartRate, let heartRate = data.heartRate, !heartRate.runs.isEmpty {
                Text("心率轨迹").font(.system(size: 11, weight: .bold)).foregroundStyle(accent)
                ShareHeartRateTrace(review: heartRate, bounds: data.bounds, ink: accent).frame(height: 64)
            }
            Divider()
            ShareMetrics(showHeartRate: showHeartRate, data: data)
            Spacer(minLength: 6)
            Text(showVenue ? data.venue ?? "SLASHWOD TRAINING" : "SLASHWOD TRAINING")
                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                .lineLimit(1).foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
        }
        .padding(24)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
        .foregroundStyle(ink)
        .background {
            SlashWODColor.background.color(for: scheme)
            LinearGradient(colors: [accent.opacity(0.18), .clear, .clear], startPoint: .topTrailing, endPoint: .bottomLeading)
        }
        .clipped()
        .environment(\.colorScheme, scheme)
    }
}

struct WorkoutStickerArtwork: View {
    static let size = CGSize(width: 360, height: 272)
    let data: ShareArtworkData
    let options: StickerOptions

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("SLASHWOD").font(.system(size: 12, weight: .black, design: .monospaced))
                Spacer()
                Text(data.date).font(.system(size: 10, weight: .semibold, design: .monospaced))
            }
            if options.showPR, let highlight = data.highlight {
                TrainingPRBadge(highlight: highlight)
                    .lineLimit(1)
                    .environment(\.colorScheme, options.style == .light ? .light : .dark)
                    .background(options.style == .orange
                                ? SlashWODColor.watchBackground.color(for: .dark).opacity(0.75) : .clear, in: Capsule())
            }
            Text(data.scoreLabel).font(.system(size: 10, weight: .bold, design: .monospaced))
                .lineLimit(1).foregroundStyle(options.style.accent)
            Text(data.score).font(.system(size: 42, weight: .black, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.3)
            if let splits = data.splits {
                Text(splits).font(.system(size: 12, weight: .bold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            if options.showHeartRate, let heartRate = data.heartRate, !heartRate.runs.isEmpty {
                ShareHeartRateTrace(review: heartRate, bounds: data.bounds, ink: options.style.accent)
                    .frame(height: 30)
            }
            ShareMetrics(showHeartRate: options.showHeartRate, data: data)
            if options.showVenue, let venue = data.venue {
                Text(venue).font(.system(size: 10, weight: .semibold)).lineLimit(1)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(options.style.ink)
        .background(options.style.fill, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).strokeBorder(options.style.ink.opacity(0.16))
        }
        .padding(8)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .center)
        .background(Color.clear)
    }
}

private struct ShareMetrics: View {
    let showHeartRate: Bool
    let data: ShareArtworkData

    var body: some View {
        HStack(spacing: 8) {
            if showHeartRate { metric("峰值心率", data.peak) }
            metric("活动热量估算", data.energy)
            if showHeartRate { metric("心率负荷", data.load) }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .semibold)).opacity(0.8)
            Text(value).font(.system(size: 15, weight: .heavy, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ShareHeartRateTrace: View {
    let review: HeartRateReview
    let bounds: ClosedRange<Date>?
    let ink: Color

    var body: some View {
        Canvas { context, size in
            guard let bounds, let vertical = HeartRateVerticalScale(runs: review.runs) else { return }
            let duration = bounds.upperBound.timeIntervalSince(bounds.lowerBound)
            for run in review.runs {
                let points = run.samples.map { sample in
                    CGPoint(x: 2 + (size.width - 4) * sample.timestamp.timeIntervalSince(bounds.lowerBound) / duration,
                            y: size.height * (vertical.maximum - sample.beatsPerMinute) / (vertical.maximum - vertical.minimum))
                }
                guard let first = points.first else { continue }
                if points.count == 1 {
                    context.fill(Path(ellipseIn: CGRect(x: first.x - 1.5, y: first.y - 1.5, width: 3, height: 3)),
                                 with: .color(ink))
                } else {
                    let path = Path { path in
                        path.move(to: first)
                        path.addLines(Array(points.dropFirst()))
                    }
                    context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .accessibilityLabel(review.completeness == .incomplete ? "心率轨迹，含缺失区间" : "心率轨迹")
    }
}

enum StickerPhotoSource {
    case demo(light: Bool)
    case photo(Image, aspectRatio: CGFloat)

    var size: CGSize {
        let aspect: CGFloat
        switch self {
        case .demo: aspect = 9.0 / 16.0
        case .photo(_, let ratio): aspect = min(8, max(0.125, ratio))
        }
        let width = min(360, 640 * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    var isDemo: Bool {
        if case .demo = self { return true }
        return false
    }
}

struct StickerPhotoArtwork: View {
    let data: ShareArtworkData
    let options: StickerOptions
    let position: StickerPosition
    let source: StickerPhotoSource

    var body: some View {
        let size = source.size
        let decal = WorkoutStickerArtwork.size
        let scale = min((size.width * 0.96) / decal.width, (size.height * 0.8) / decal.height)
        ZStack(alignment: position == .top ? .top : .bottom) {
            switch source {
            case .demo(let light): StickerDemoBackdrop(light: light)
            case .photo(let image, _):
                image.resizable().scaledToFill().frame(width: size.width, height: size.height).clipped()
            }
            WorkoutStickerArtwork(data: data, options: options)
                .scaleEffect(scale)
                .frame(width: decal.width * scale, height: decal.height * scale)
                .padding(.vertical, size.height * 0.025)
        }
        .frame(width: size.width, height: size.height).clipped()
    }
}

private struct StickerDemoBackdrop: View {
    let light: Bool

    var body: some View {
        let scheme: ColorScheme = light ? .light : .dark
        let wall = SlashWODColor.fieldBackground.color(for: scheme)
        let floor = SlashWODColor.border.color(for: scheme)
        let rack = SlashWODColor.textSecondary.color(for: scheme).opacity(0.72)
        Canvas { context, size in
            let w = size.width, h = size.height
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [wall, floor]), startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
            let floorY = h * 0.61
            context.fill(Path(CGRect(x: 0, y: floorY, width: w, height: h - floorY)), with: .color(floor))
            var perspective = Path()
            for x in stride(from: -w, through: w * 2, by: max(1, w / 3)) {
                perspective.move(to: CGPoint(x: w * 0.51, y: floorY))
                perspective.addLine(to: CGPoint(x: x, y: h))
            }
            context.stroke(perspective, with: .color(rack.opacity(0.4)), lineWidth: 1)
            for x in [w * 0.17, w * 0.37, w * 0.74, w * 0.9] {
                context.fill(Path(CGRect(x: x, y: h * 0.2, width: w * 0.025, height: h * 0.52)), with: .color(rack))
            }
            context.fill(Path(CGRect(x: w * 0.11, y: h * 0.25, width: w * 0.81, height: h * 0.018)), with: .color(rack))
        }
        .accessibilityLabel(light ? "亮色示例底图" : "暗色示例底图")
    }
}
#endif
