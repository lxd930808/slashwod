@preconcurrency import ActivityKit
import AVFoundation
import SlashWODWorkout
import UIKit

@MainActor final class PhoneWorkoutLiveActivity {
    private var activity: Activity<SlashWODWorkoutAttributes>?
    private var desired: PhoneWorkoutActivitySnapshot?
    private var submitted: PhoneWorkoutActivitySnapshot?
    private var lastSubmission = ContinuousClock.now
    private var task: Task<Void, Never>?
    private var checkedExisting = false

    func update(_ snapshot: PhoneWorkoutActivitySnapshot?) {
        desired = snapshot
        guard task == nil else { return }
        task = Task { [weak self] in await self?.reconcile() }
    }

    private func reconcile() async {
        defer { task = nil }
        if !checkedExisting {
            checkedExisting = true
            for existing in Activity<SlashWODWorkoutAttributes>.activities {
                if existing.attributes.sessionID == desired?.sessionID, activity == nil {
                    activity = existing
                } else {
                    await existing.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        while true {
            if let activity, activity.attributes.sessionID != desired?.sessionID {
                await activity.end(nil, dismissalPolicy: .immediate)
                self.activity = nil
                submitted = nil
                continue
            }
            guard let latest = desired else { return }
            if activity == nil {
                guard ActivityAuthorizationInfo().areActivitiesEnabled,
                      UIApplication.shared.applicationState == .active else { return }
                activity = try? Activity.request(attributes: SlashWODWorkoutAttributes(sessionID: latest.sessionID),
                    content: content(latest), pushType: nil)
                if activity != nil { submitted = latest; lastSubmission = .now }
                return
            }
            guard let activity, latest != submitted else { return }
            let heartRateOnly = submitted.map {
                $0.stageTitle == latest.stageTitle && $0.format == latest.format && $0.clock == latest.clock
                    && $0.rounds == latest.rounds && $0.paused == latest.paused && $0.synchronized == latest.synchronized
            } ?? false
            if heartRateOnly, latest.bpm != nil, lastSubmission.duration(to: .now) < .seconds(5) { return }
            await activity.update(content(latest))
            submitted = latest
            lastSubmission = .now
        }
    }

    private func content(_ snapshot: PhoneWorkoutActivitySnapshot) -> ActivityContent<PhoneWorkoutActivitySnapshot> {
        ActivityContent(state: snapshot, staleDate: nil)
    }
}

@MainActor final class PhoneMinuteCue {
    private var player: AVAudioPlayer?

    func play() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Ambient mixes automatically and respects the silent switch.
            try session.setCategory(.ambient)
            if player == nil { player = try AVAudioPlayer(data: Self.tone()) }
            player?.currentTime = 0
            player?.play()
        } catch { }
    }

    private static func tone() -> Data {
        let rate = 22050
        let count = rate / 11
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ number: T) {
            var bytes = number.littleEndian
            withUnsafeBytes(of: &bytes) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + count * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2))
        append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(count * 2))
        for index in 0..<count {
            let envelope = pow(sin(.pi * Double(index) / Double(count)), 2)
            append(Int16(3000 * envelope * sin(2 * .pi * 880 * Double(index) / Double(rate))))
        }
        return data
    }
}

@MainActor enum PhoneKioskSystem {
    static func setAwake(_ awake: Bool) { UIApplication.shared.isIdleTimerDisabled = awake }

    static func orient(landscape: Bool) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscape : .portrait))
    }
}
