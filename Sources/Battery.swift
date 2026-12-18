import Foundation
import IOKit

/// The MacBook Neo nests charge counters in BatteryData and omits CellVoltage.
struct BatteryCapacity {
    let remainingWh: Double
    let fullWh: Double
    let designWh: Double
    let healthPercent: Int

    init(_ properties: [String: Any]) {
        let data = properties["BatteryData"] as? [String: Any] ?? [:]
        func value(_ key: String) -> Double? {
            ((properties[key] as? NSNumber) ?? (data[key] as? NSNumber))?.doubleValue
        }
        let remaining = value("AppleRawCurrentCapacity") ?? value("RemainingCapacity") ?? 0
        let full = value("NominalChargeCapacity") ?? value("AppleRawMaxCapacity")
            ?? value("FullChargeCapacity") ?? 0
        let design = value("DesignCapacity") ?? 0
        // Use live pack voltage only to identify a single series group. Using it
        // directly for Wh would make the capacity drift with state of charge.
        let count = (data["CellVoltage"] as? [Any])?.count ?? 0
        let voltage = value("Voltage") ?? 0
        let groups = count > 0 ? count : ((2500...4600).contains(voltage) ? 1 : 3)
        let whPerMAh = 3.86 * Double(groups) / 1000
        remainingWh = remaining * whPerMAh
        fullWh = full * whPerMAh
        designWh = design * whPerMAh
        healthPercent = design > 0 ? Int((full / design * 100).rounded()) : 0
    }
}

/// A single reading from the AppleSmartBattery IOKit service.
struct BatteryReading {
    let watts: Double          // >0 discharging, <0 charging
    let accessoryWatts: Double // power the Mac is supplying to USB-C devices (e.g. charging a phone)
    let systemWatts: Double?   // whole-system power from the SMC (includes USB-C devices); works on AC too
    let percent: Int
    let remainingWh: Double    // charge left, from the gauge's raw mAh × nominal pack voltage
    let fullWh: Double         // full-charge capacity today
    let designWh: Double       // capacity when new
    let minutesLeft: Int?      // nil while calculating / on AC
    let externalConnected: Bool
    let isCharging: Bool
    let adapterWatts: Int?
    let healthPercent: Int
    let cycles: Int
    let tempC: Double

    /// Power used by the Mac itself (excluding USB-C devices), on battery or AC.
    var macWatts: Double? {
        let total = systemWatts ?? (externalConnected ? nil : watts)
        return total.map { max($0 - accessoryWatts, 0) }
    }

    static func read() -> BatteryReading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let p = unmanaged?.takeRetainedValue() as? [String: Any] else { return nil }

        func int(_ k: String) -> Int { (p[k] as? NSNumber)?.intValue ?? 0 }
        let amps = Double((p["InstantAmperage"] as? NSNumber)?.int64Value ?? 0) / 1000
        let volts = Double(int("Voltage")) / 1000
        let external = (p["ExternalConnected"] as? Bool) ?? false
        let avgTTE = int("AvgTimeToEmpty")
        let adapter = (p["AdapterDetails"] as? [String: Any])?["Watts"] as? NSNumber
        let capacity = BatteryCapacity(p)
        // One entry per USB-C port; "Watts" is in milliwatts.
        let portsOut = (p["PowerOutDetails"] as? [[String: Any]]) ?? []
        let accessoryMilliwatts = portsOut.compactMap { ($0["Watts"] as? NSNumber)?.doubleValue }.reduce(0, +)

        // The SMC's battery power updates every few seconds; the gauge's current only about once a minute.
        let smcBattery = external ? nil : SMC.shared.float("PPBR").map(Double.init).flatMap { $0 > 0 ? $0 : nil }
        let system = SMC.shared.float("PSTR").map(Double.init).flatMap { $0 > 0 ? $0 : nil }

        return BatteryReading(
            watts: smcBattery ?? -amps * volts,
            // Ports report ~0.1 W with nothing attached; treat that as zero.
            accessoryWatts: accessoryMilliwatts >= 500 ? accessoryMilliwatts / 1000 : 0,
            systemWatts: system,
            percent: int("CurrentCapacity"),
            remainingWh: capacity.remainingWh,
            fullWh: capacity.fullWh,
            designWh: capacity.designWh,
            minutesLeft: (!external && avgTTE > 0 && avgTTE < 65535) ? avgTTE : nil,
            externalConnected: external,
            isCharging: (p["IsCharging"] as? Bool) ?? false,
            adapterWatts: adapter?.intValue,
            // NominalChargeCapacity is what System Settings' "Maximum Capacity" is based on.
            healthPercent: capacity.healthPercent,
            cycles: int("CycleCount"),
            tempC: Double(int("Temperature")) / 100
        )
    }
}

/// Rolling history of battery discharge watts. `nil` entries mark time spent on AC.
struct PowerHistory {
    private(set) var samples: [(date: Date, watts: Double?)] = []
    let span: TimeInterval

    init(span: TimeInterval) { self.span = span }

    mutating func append(_ watts: Double?, at date: Date = Date()) {
        samples.append((date, watts))
        samples.removeAll { date.timeIntervalSince($0.date) > span }
    }

    /// Average over the window, or nil if any of it was on AC or history doesn't cover it yet.
    func average(over seconds: TimeInterval, requireFullWindow: Bool = false) -> Double? {
        guard let last = samples.last?.date else { return nil }
        let window = samples.filter { last.timeIntervalSince($0.date) <= seconds }
        if requireFullWindow, let first = window.first, last.timeIntervalSince(first.date) < seconds * 0.9 { return nil }
        let vals = window.compactMap(\.watts)
        guard !vals.isEmpty, vals.count == window.count else { return nil }
        return vals.reduce(0, +) / Double(vals.count)
    }
}
