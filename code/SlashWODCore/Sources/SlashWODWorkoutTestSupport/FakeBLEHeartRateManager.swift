import Foundation
import SlashWODCore

@MainActor public final class FakeBLEHeartRateManager: BLEHeartRateManaging {
    public private(set) var state = BLEHeartRateState() {
        didSet { onChange?() }
    }
    public var onChange: (@MainActor () -> Void)?
    public var onMeasurement: (@MainActor (BLEHeartRatePacketParser.Measurement) -> Void)?
    public let strap = DiscoveredBLEStrap(id: UUID(), name: "Test BLE Strap", rssi: -48)

    public init() {}
    public func scan() { state.discovered = [strap]; if state.connected == nil { state.status = .scanning } }
    public func stopScan() { if state.status == .scanning { state.status = .disconnected } }
    public func connect(_ id: UUID) {
        guard id == strap.id else { return }
        state.connected = strap
        state.batteryPercent = 87
        state.status = .connected
    }
    public func disconnect() {
        state = BLEHeartRateState()
        state.status = .disconnected
    }
    public func useTimerOnly() { state = BLEHeartRateState() }
    public func send(_ packet: Data) {
        guard state.status == .connected, let measurement = BLEHeartRatePacketParser.measurement(packet) else { return }
        state.poorContact = measurement.contact == .poor
        state.latestBPM = state.poorContact || measurement.beatsPerMinute == 0 ? nil : measurement.beatsPerMinute
        onMeasurement?(measurement)
    }
}
