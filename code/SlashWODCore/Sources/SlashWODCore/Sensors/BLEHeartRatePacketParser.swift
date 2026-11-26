import Foundation

public enum BLEHeartRatePacketParser {
    public enum Contact: Equatable, Sendable { case unsupported, poor, detected }

    public struct Measurement: Equatable, Sendable {
        public let beatsPerMinute: Int
        public let contact: Contact
        public let energyExpendedKilojoules: UInt16?
        public let rrIntervals: [UInt16]
        public var rrIntervalsInSeconds: [Double] { rrIntervals.map { Double($0) / 1024 } }
    }

    public static func measurement(_ data: Data) -> Measurement? {
        let bytes = Array(data)
        guard let flags = bytes.first, bytes.count >= 2 else { return nil }
        var offset = 1
        func nextUInt16() -> UInt16? {
            guard bytes.count - offset >= 2 else { return nil }
            defer { offset += 2 }
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        let bpm: Int
        if flags & 0x01 != 0 {
            guard let value = nextUInt16() else { return nil }
            bpm = Int(value)
        } else {
            bpm = Int(bytes[offset])
            offset += 1
        }
        let contact: Contact = flags & 0x04 == 0 ? .unsupported : flags & 0x02 == 0 ? .poor : .detected
        var energy: UInt16?
        if flags & 0x08 != 0 {
            guard let value = nextUInt16() else { return nil }
            energy = value
        }
        var intervals: [UInt16] = []
        if flags & 0x10 != 0 {
            guard bytes.count > offset, (bytes.count - offset).isMultiple(of: 2) else { return nil }
            while let value = nextUInt16() { intervals.append(value) }
        }
        guard offset == bytes.count else { return nil }
        return Measurement(beatsPerMinute: bpm, contact: contact, energyExpendedKilojoules: energy, rrIntervals: intervals)
    }

    public static func batteryPercent(_ data: Data) -> Int? {
        guard data.count == 1, let percent = data.first, percent <= 100 else { return nil }
        return Int(percent)
    }
}

public struct DiscoveredBLEStrap: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int?

    public init(id: UUID, name: String, rssi: Int?) {
        self.id = id; self.name = name; self.rssi = rssi
    }
}

public struct BLEHeartRateState: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case timerOnly, scanning, connecting, connected, disconnected, unavailable
    }
    public var status: Status = .timerOnly
    public var discovered: [DiscoveredBLEStrap] = []
    public var connected: DiscoveredBLEStrap?
    public var batteryPercent: Int?
    public var latestBPM: Int?
    public var poorContact = false
    public var notice: String?

    public init() {}
}

@MainActor public protocol BLEHeartRateManaging: AnyObject {
    var state: BLEHeartRateState { get }
    var onChange: (@MainActor () -> Void)? { get set }
    var onMeasurement: (@MainActor (BLEHeartRatePacketParser.Measurement) -> Void)? { get set }
    func scan()
    func stopScan()
    func connect(_ id: UUID)
    func disconnect()
    func useTimerOnly()
}
