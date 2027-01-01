import XCTest
@testable import SnapCore

final class SystemReportsTests: XCTestCase {
    func testBatteryPluggedIn() {
        XCTAssertEqual(state(plugged: true, charging: false), .full(percent: 62))
        XCTAssertEqual(state(plugged: true, charging: true, full: 48), .fullIn(minutes: 48))
        XCTAssertEqual(state(plugged: true, charging: true, full: -1), .charging(percent: 62), "the system hasn't worked it out yet")
        XCTAssertTrue(state(plugged: true, charging: true).isPluggedIn)
    }

    func testBatteryOnItsOwn() {
        XCTAssertEqual(state(plugged: false, charging: false, empty: 190), .left(minutes: 190))
        XCTAssertEqual(state(plugged: false, charging: false, empty: -1), .onBattery(percent: 62))
        XCTAssertFalse(state(plugged: false, charging: false).isPluggedIn)
    }

    func testBatteryHealth() {
        XCTAssertEqual(BatteryState.health(now: 4_100, new: 5_000), 82)
        XCTAssertEqual(BatteryState.health(now: 5_200, new: 5_000), 100, "a new battery can hold more than promised")
        XCTAssertNil(BatteryState.health(now: 4_100, new: 0))
    }

    func testBudsOfTheConnectedDeviceOnly() {
        let report = Data("""
        {"SPBluetoothDataType": [{"controller_properties": {}, "device_connected": [
            {"Keyboard": {"device_batteryLevelMain": "71%"}},
            {"Buds": {"device_batteryLevelLeft": "80%", "device_batteryLevelRight": "75%", "device_batteryLevelCase": "40%"}},
            {"Speaker": {"device_address": "00"}}
        ], "device_not_connected": [{"Old Buds": {"device_batteryLevelLeft": "10%"}}]}]}
        """.utf8)
        let buds = BudLevels(report: report, device: "Buds")
        XCTAssertEqual([buds?.left, buds?.right, buds?.box, buds?.whole], ["80%", "75%", "40%", nil])
        XCTAssertEqual(BudLevels(report: report, device: "Keyboard")?.whole, "71%")
        XCTAssertNil(BudLevels(report: report, device: "Speaker"))
        XCTAssertNil(BudLevels(report: report, device: "Old Buds"))
        XCTAssertNil(BudLevels(report: Data("not a report".utf8), device: "Buds"))
    }

    func testPowerUsesTheLastSampleInOrder() {
        let report = """
        Processes: 400 total
        PID    POWER
        1      90.0
        2      80.0

        Processes: 401 total
        PID    POWER
        312    24.8
        77*    3.1
        9      0.2
        """
        XCTAssertEqual(PowerReport.hungriest(in: report), [312, 77])
        XCTAssertEqual(PowerReport.hungriest(in: ""), [])
    }

    private func state(plugged: Bool, charging: Bool, full: Int = 30, empty: Int = 30) -> BatteryState {
        BatteryState(percent: 62, isPluggedIn: plugged, isCharging: charging, minutesToFull: full, minutesToEmpty: empty)
    }
}
