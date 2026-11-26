#if canImport(CoreBluetooth)
import CoreBluetooth
import Foundation
import SlashWODCore

@MainActor
public final class CoreBluetoothHeartRateManager: NSObject, BLEHeartRateManaging {
    private static let heartRate = CBUUID(string: "180D")
    private static let battery = CBUUID(string: "180F")
    private static let measurement = CBUUID(string: "2A37")
    private static let batteryLevel = CBUUID(string: "2A19")

    public private(set) var state = BLEHeartRateState() {
        didSet { if oldValue != state { onChange?() } }
    }
    public var onChange: (@MainActor () -> Void)?
    public var onMeasurement: (@MainActor (BLEHeartRatePacketParser.Measurement) -> Void)?
    private var central: CBCentralManager?
    private var candidates: [UUID: CBPeripheral] = [:]
    private var selected: CBPeripheral?
    private var reconnectID: UUID?
    private var wantsScan = false
    private var connectionTimeout: Task<Void, Never>?
    private var measurementTimeout: Task<Void, Never>?

    public func scan() {
        wantsScan = true
        if central == nil {
            state.status = .scanning
            central = CBCentralManager(delegate: self, queue: nil)
        } else if let central {
            centralManagerDidUpdateState(central)
        }
    }

    public func stopScan() {
        wantsScan = false
        central?.stopScan()
        if state.status == .scanning { state.status = .disconnected }
    }

    public func connect(_ id: UUID) {
        guard let central, central.state == .poweredOn, let peripheral = candidates[id] else { return }
        guard selected?.identifier != id else { peripheral.readRSSI(); return }
        disconnect()
        wantsScan = false
        central.stopScan()
        selected = peripheral
        state.status = .connecting
        central.connect(peripheral)
        connectionTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.connectionFailed("连接超时，请检查心率带是否被其他设备占用。")
        }
    }

    public func disconnect() {
        reconnectID = nil
        resetActiveConnection(cancelPeripheral: true, keepDiscovered: true)
    }

    public func useTimerOnly() {
        reconnectID = nil
        stopScan()
        resetActiveConnection(cancelPeripheral: true, keepDiscovered: false)
        candidates.removeAll()
        state = BLEHeartRateState()
    }

    private func resetActiveConnection(cancelPeripheral: Bool, keepDiscovered: Bool) {
        connectionTimeout?.cancel()
        connectionTimeout = nil
        measurementTimeout?.cancel()
        measurementTimeout = nil
        let previous = selected
        selected = nil
        if let previous {
            previous.delegate = nil
            if cancelPeripheral { central?.cancelPeripheralConnection(previous) }
        }
        var next = BLEHeartRateState()
        if keepDiscovered { next.discovered = state.discovered }
        next.status = .disconnected
        state = next
    }

    private func connectionFailed(_ notice: String) {
        reconnectID = nil
        resetActiveConnection(cancelPeripheral: true, keepDiscovered: true)
        state.notice = notice
    }
}

extension CoreBluetoothHeartRateManager: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if let targetID = reconnectID {
                reconnectID = nil
                if let recovered = central.retrievePeripherals(withIdentifiers: [targetID]).first {
                    candidates[targetID] = recovered
                    state.notice = nil
                    connect(targetID)
                    return
                }
                state.notice = "蓝牙已恢复，请重新扫描连接心率带。"
            }
            guard wantsScan else { return }
            if selected == nil { state.status = .scanning }
            state.notice = nil
            central.scanForPeripherals(withServices: [Self.heartRate])
        case .unknown:
            break
        case .resetting:
            if let activeID = selected?.identifier {
                reconnectID = activeID
            }
            resetActiveConnection(cancelPeripheral: false, keepDiscovered: false)
            candidates.removeAll()
            if wantsScan { state.status = .scanning }
            if reconnectID != nil {
                state.notice = "系统蓝牙正在重置，恢复后会自动尝试重连心率带。"
            }
        default:
            reconnectID = nil
            if selected == nil && !wantsScan { return }
            resetActiveConnection(cancelPeripheral: true, keepDiscovered: false)
            candidates.removeAll()
            state.status = .unavailable
            state.notice = central.state == .poweredOff ? "请开启蓝牙后重新扫描。" : "此设备的蓝牙当前不可用，请检查系统权限。"
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard wantsScan else { return }
        let id = peripheral.identifier
        candidates[id] = peripheral
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "蓝牙心率带"
        let entry = DiscoveredBLEStrap(id: id, name: name, rssi: RSSI.intValue == 127 ? nil : RSSI.intValue)
        var straps = state.discovered.filter { $0.id != id }
        straps.append(entry)
        state.discovered = straps.sorted { ($0.rssi ?? Int.min) > ($1.rssi ?? Int.min) }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard selected === peripheral else { central.cancelPeripheralConnection(peripheral); return }
        peripheral.delegate = self
        peripheral.discoverServices([Self.heartRate, Self.battery])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        guard selected === peripheral else { return }
        connectionFailed("连接心率带失败，可以重新扫描或继续纯计时。")
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        guard selected === peripheral else { return }
        connectionFailed("心率带已断开，训练继续计时。")
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard selected === peripheral else { return }
        guard error == nil, let services = peripheral.services, services.contains(where: { $0.uuid == Self.heartRate }) else {
            connectionFailed("设备未提供标准心率服务。")
            return
        }
        for service in services {
            if service.uuid == Self.heartRate { peripheral.discoverCharacteristics([Self.measurement], for: service) }
            if service.uuid == Self.battery { peripheral.discoverCharacteristics([Self.batteryLevel], for: service) }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        guard selected === peripheral else { return }
        if service.uuid == Self.heartRate {
            guard error == nil, let measurement = service.characteristics?.first(where: { $0.uuid == Self.measurement }) else {
                connectionFailed("设备未提供标准心率读数。")
                return
            }
            peripheral.setNotifyValue(true, for: measurement)
        } else if service.uuid == Self.battery, error == nil,
                  let battery = service.characteristics?.first(where: { $0.uuid == Self.batteryLevel }) {
            if battery.properties.contains(.read) { peripheral.readValue(for: battery) }
            if battery.properties.contains(.notify) { peripheral.setNotifyValue(true, for: battery) }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                           error: (any Error)?) {
        guard selected === peripheral, characteristic.uuid == Self.measurement else { return }
        guard error == nil, characteristic.isNotifying else {
            connectionFailed("心率带无法发送实时读数。")
            return
        }
        connectionTimeout?.cancel()
        connectionTimeout = nil
        var next = state
        next.connected = state.discovered.first { $0.id == peripheral.identifier }
            ?? DiscoveredBLEStrap(id: peripheral.identifier, name: peripheral.name ?? "蓝牙心率带", rssi: nil)
        next.status = .connected
        state = next
        peripheral.readRSSI()
    }

    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: (any Error)?) {
        guard selected === peripheral, let connected = state.connected, error == nil, RSSI.intValue != 127 else { return }
        state.connected = DiscoveredBLEStrap(id: connected.id, name: connected.name, rssi: RSSI.intValue)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard selected === peripheral, error == nil, let value = characteristic.value else { return }
        if characteristic.uuid == Self.batteryLevel {
            state.batteryPercent = BLEHeartRatePacketParser.batteryPercent(value)
        } else if characteristic.uuid == Self.measurement,
                  let measurement = BLEHeartRatePacketParser.measurement(value) {
            measurementTimeout?.cancel()
            measurementTimeout = nil
            var next = state
            next.poorContact = measurement.contact == .poor
            next.latestBPM = next.poorContact || measurement.beatsPerMinute == 0 ? nil : measurement.beatsPerMinute
            state = next
            if next.latestBPM != nil {
                measurementTimeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self?.state.latestBPM = nil
                }
            }
            onMeasurement?(measurement)
        }
    }
}
#endif
