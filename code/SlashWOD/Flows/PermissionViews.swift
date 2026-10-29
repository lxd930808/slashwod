import SwiftUI
import AVFoundation
import SlashWODUI

struct WelcomeView: View {
    let enter: () -> Void
    var body: some View {
        NavigationStack {
            ReviewPage {
                Text("在 iPhone 准备课表，在 Apple Watch 记录训练。").font(.title2.bold())
                ReviewCard {
                    Text("直接开始，无需注册").font(.headline)
                    Text("个人资料可以以后再填。录入课表和能力都有手动方式。")
                }
                ReviewCard {
                    Text("用到时，再由你选择").font(.headline)
                    Text("拍照时说明相机权限；首次开练前说明健康权限。AI 各项用途分别说明、分别同意。")
                }
                Text("未连接 Watch 也能准备内容；训练记录需要 Watch，并先同步课表。")
                Button("进入今日", action: enter).buttonStyle(CapturePrimaryButton())
            }.navigationTitle("为下一次训练准备")
        }.interactiveDismissDisabled()
    }
}

struct SystemSettingsLink: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button("打开系统设置") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
    }
}

struct HealthPermissionHelpView: View {
    var body: some View {
        ReviewPage {
            Text("训练由 Apple Watch 记录").font(.headline)
            Text("开始训练前需要以下健康授权").font(.subheadline)
            ReviewCard {
                permission("保存训练", reason: "记录到 Apple「健康」")
                Divider()
                permission("读取心率", reason: "训练中显示，训练后复盘")
                Divider()
                permission("读取活动能量", reason: "训练中显示，训练后复盘")
            }
            ReviewNotice("缺少授权时不能开始训练，但可以准备课表、维护能力。")
            SystemSettingsLink().buttonStyle(DesignButtonStyle())
            Text("健康 → 数据访问与设备 → SlashWOD").font(.footnote)
            Text("Watch 上也需要允许").font(.footnote)
        }.navigationTitle("健康权限")
    }
    private func permission(_ title: String, reason: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(reason).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct CameraPermissionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var status = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var requesting = false
    let authorized: () -> Void
    var body: some View {
        NavigationStack {
            ReviewPage {
                Text("相机只在拍照时使用").font(.headline)
                if status == .notDetermined {
                    Button("继续到系统相机授权") {
                        requesting = true
                        Task { @MainActor in
                            _ = await AVCaptureDevice.requestAccess(for: .video)
                            status = AVCaptureDevice.authorizationStatus(for: .video); requesting = false
                            if status == .authorized { dismiss(); authorized() }
                        }
                    }.disabled(requesting)
                } else if status == .authorized {
                    Button("继续拍照") { dismiss(); authorized() }
                } else {
                    ReviewNotice(status == .restricted ? "相机访问受系统限制，可改用相册或手动录入。" : "请到系统设置中允许 SlashWOD 使用相机。")
                    Text("设置 → App → SlashWOD → 相机").font(.footnote)
                    SystemSettingsLink()
                }
                Button("改用相册或手动录入") { dismiss() }
            }.navigationTitle("拍下今天的课表")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { status = AVCaptureDevice.authorizationStatus(for: .video) }
        }
    }
}
