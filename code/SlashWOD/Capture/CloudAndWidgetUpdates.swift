import CloudKit
import Combine
import Foundation
import Network
import SlashWODCore
import SlashWODPersistence
import WidgetKit

/// Connects durable repository changes and current-day readiness to system services.
@MainActor final class CloudAndWidgetUpdates {
    static let enabledKey = "B12.iCloudEnabled"
    private let repository: LocalTrainingRepository
    private let readiness: ReadinessCoordinator
    private let cloud: CloudSyncCoordinator
    private let monitor = NWPathMonitor()
    private let store: WidgetSnapshotStore?
    private var observedContents: LocalData
    private var observers = Set<AnyCancellable>()
    private var foreground: Task<Void, Never>?
    private var deferredCommit: Task<Void, Never>?

    init(repository: LocalTrainingRepository, readiness: ReadinessCoordinator, cloud: CloudSyncCoordinator) {
        self.repository = repository
        self.readiness = readiness
        self.cloud = cloud
        observedContents = repository.snapshot().contents
        store = WidgetSnapshotStore.shared()
        repository.didCommit
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.queueCommit() }
            .store(in: &observers)
        readiness.$result.sink { [weak self] result in self?.refreshWidgets(result: result) }.store(in: &observers)
        NotificationCenter.default.publisher(for: .CKAccountChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in await self?.cloud.syncNow() }
            }
            .store(in: &observers)
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor in self?.cloud.networkDidChange(isOnline: connected) }
        }
        monitor.start(queue: DispatchQueue(label: "SlashWOD.CloudNetwork"))
    }

    deinit { monitor.cancel(); foreground?.cancel(); deferredCommit?.cancel() }

    func sceneDidChange(active: Bool) {
        foreground?.cancel()
        foreground = nil
        guard active else { return }
        refreshWidgets(result: readiness.result)
        foreground = Task { [weak self] in
            while !Task.isCancelled {
                guard let cloud = self?.cloud else { return }
                await cloud.syncNow()
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
            }
        }
    }

    private func queueCommit() {
        // A pull can itself commit the repository. Wait for the commit to unwind.
        guard deferredCommit == nil else { return }
        deferredCommit = Task { [weak self] in
            guard let self else { return }
            deferredCommit = nil
            let current = repository.snapshot().contents
            let previous = observedContents
            observedContents = current
            let dashboardChanged = current.trainings != previous.trainings
                || current.preparation.pendingPlan != previous.preparation.pendingPlan
            if dashboardChanged || current.abilities != previous.abilities || current.deletedTrainings != previous.deletedTrainings
                || current.preparation.queuedPlans != previous.preparation.queuedPlans || current.retiredPlans != previous.retiredPlans {
                cloud.localDataDidChange()
            }
            if dashboardChanged { refreshWidgets(result: readiness.result) }
        }
    }

    private func refreshWidgets(result: ReadinessResult) {
        guard let store else { return }
        let contents = repository.snapshot().contents
        guard let snapshot = try? WidgetDashboardSnapshot(records: contents.trainings, pendingPlan: contents.preparation.pendingPlan,
            readiness: result, at: .now, calendar: .current), (try? store.save(snapshot)) == true else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
