// swiftc Sources/{Battery,SMC}.swift Tests/BatteryCapacityTests.swift -o /tmp/PowerBarTests && /tmp/PowerBarTests
import Foundation

@main
enum BatteryCapacityTests {
    static func main() {
        let gauge = ["AppleRawCurrentCapacity": 3170, "AppleRawMaxCapacity": 9571,
                     "NominalChargeCapacity": 9645, "DesignCapacity": 9516]
        let neo = BatteryCapacity(["BatteryData": gauge, "Voltage": 3736])
        precondition(abs(neo.remainingWh - 12.2362) < 0.001)
        precondition(abs(neo.fullWh - 37.2297) < 0.001)
        precondition(abs(neo.designWh - 36.73176) < 0.001)
        precondition(neo.healthPercent == 101)
        let charging = BatteryCapacity(["BatteryData": gauge, "Voltage": 4300])
        precondition(charging.fullWh == neo.fullWh)

        // A real zero at the top level wins over a stale nested value.
        let legacy = BatteryCapacity(["AppleRawCurrentCapacity": 0, "NominalChargeCapacity": 5000,
                                      "DesignCapacity": 6250, "BatteryData": gauge, "Voltage": 11980])
        precondition(legacy.remainingWh == 0 && legacy.healthPercent == 80)
        precondition(abs(legacy.fullWh - 57.9) < 0.001)
        let explicit = BatteryCapacity(["BatteryData": ["CellVoltage": [3900, 3900]],
                                        "AppleRawMaxCapacity": 5000])
        precondition(abs(explicit.fullWh - 38.6) < 0.001)
        print("Battery capacity tests passed")
    }
}
