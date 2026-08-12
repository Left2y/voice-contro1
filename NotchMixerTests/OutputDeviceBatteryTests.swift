import CoreAudio
import XCTest
@testable import NotchMixer

final class OutputDeviceBatteryTests: XCTestCase {
    @MainActor
    func testAppModelPublishesCurrentBluetoothDeviceBattery() async {
        let device = snapshot(
            name: "AirPods Pro",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let model = AppModel(
            discovery: EmptyBatteryTestDiscovery(),
            outputDevices: BatteryTestOutputDevices(device: device),
            outputDeviceBatteryProvider: BatteryTestProvider(
                snapshot: OutputDeviceBatterySnapshot(
                    mainPercentage: 87,
                    leftPercentage: nil,
                    rightPercentage: nil,
                    casePercentage: nil
                )
            ),
            startsMonitoring: false,
            restoresStoredChannels: false
        )

        for _ in 0..<20 where model.outputDeviceBattery == nil {
            await Task.yield()
        }

        XCTAssertEqual(model.outputDeviceBattery?.displayPercentage, 87)
        XCTAssertEqual(model.outputDeviceStatusLabel, "AirPods Pro · 87%")
    }

    func testParsesMainBatteryForExactConnectedDevice() {
        let propertyList: [String: Any] = [
            "_items": [[
                "device_connected": [[
                    "AirPods Pro": [
                        "device_batteryLevelMain": "83%"
                    ]
                ]]
            ]]
        ]

        let battery = OutputDeviceBatteryParser.battery(
            forDeviceNamed: "AirPods Pro",
            in: propertyList
        )

        XCTAssertEqual(battery?.displayPercentage, 83)
        XCTAssertEqual(battery?.compactLabel, "83%")
        XCTAssertEqual(battery?.detailLabel, "83%")
        XCTAssertEqual(battery?.systemImageName, "battery.100percent")
    }

    func testParsesEarbudsAndCaseAndUsesLowerEarbudLevel() {
        let propertyList: [String: Any] = [
            "controller": [
                "device_connected": [[
                    "  AirPods   Pro  ": [
                        "device_batteryLevelLeft": "72%",
                        "device_batteryLevelRight": NSNumber(value: 64),
                        "device_batteryLevelCase": "51%"
                    ]
                ]]
            ]
        ]

        let battery = OutputDeviceBatteryParser.battery(
            forDeviceNamed: "airpods pro",
            in: propertyList
        )

        XCTAssertEqual(battery?.displayPercentage, 64)
        XCTAssertEqual(battery?.detailLabel, "左 72% · 右 64% · 盒 51%")
        XCTAssertEqual(battery?.systemImageName, "battery.75percent")
    }

    func testIgnoresDisconnectedAndNameMismatchedDevices() {
        let propertyList: [String: Any] = [
            "device_not_connected": [[
                "AirPods Pro": [
                    "device_batteryLevelMain": "95%"
                ]
            ]],
            "device_connected": [[
                "Beats Studio Pro": [
                    "device_batteryLevelMain": "60%"
                ]
            ]]
        ]

        XCTAssertNil(
            OutputDeviceBatteryParser.battery(
                forDeviceNamed: "AirPods Pro",
                in: propertyList
            )
        )
    }

    func testRejectsMissingOrInvalidActiveDeviceBattery() {
        let propertyList: [String: Any] = [
            "device_connected": [[
                "AirPods Pro": [
                    "device_batteryLevelMain": "unknown",
                    "device_batteryLevelCase": "140%"
                ]
            ]]
        ]

        XCTAssertNil(
            OutputDeviceBatteryParser.battery(
                forDeviceNamed: "AirPods Pro",
                in: propertyList
            )
        )
    }

    func testOnlyBluetoothTransportsAdvertiseAccessoryBatterySupport() {
        let bluetooth = snapshot(
            name: "AirPods Pro",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let bluetoothLE = snapshot(
            name: "AirPods Pro",
            transportType: kAudioDeviceTransportTypeBluetoothLE
        )
        let builtIn = snapshot(
            name: "MacBook Pro 扬声器",
            transportType: kAudioDeviceTransportTypeBuiltIn
        )
        let airPlay = snapshot(
            name: "HomePod",
            transportType: kAudioDeviceTransportTypeAirPlay
        )

        XCTAssertTrue(bluetooth.supportsAccessoryBattery)
        XCTAssertTrue(bluetoothLE.supportsAccessoryBattery)
        XCTAssertFalse(builtIn.supportsAccessoryBattery)
        XCTAssertFalse(airPlay.supportsAccessoryBattery)
    }

    private func snapshot(
        name: String,
        transportType: UInt32
    ) -> HALAudioOutputDevice.Snapshot {
        HALAudioOutputDevice.Snapshot(
            objectID: 1,
            uid: name,
            name: name,
            isDefault: true,
            kind: .headphones,
            transportType: transportType
        )
    }
}

private struct EmptyBatteryTestDiscovery: AudioProcessDiscovering {
    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        []
    }
}

private final class BatteryTestOutputDevices: AudioOutputDeviceManaging {
    private let device: HALAudioOutputDevice.Snapshot

    init(device: HALAudioOutputDevice.Snapshot) {
        self.device = device
    }

    func current() -> HALAudioOutputDevice.Snapshot? {
        device
    }

    func available() -> [HALAudioOutputDevice.Snapshot] {
        [device]
    }

    func select(uid: String) -> OSStatus {
        uid == device.uid ? noErr : kAudioHardwareBadObjectError
    }
}

private struct BatteryTestProvider: OutputDeviceBatteryProviding {
    let snapshot: OutputDeviceBatterySnapshot?

    func battery(
        for device: HALAudioOutputDevice.Snapshot
    ) async -> OutputDeviceBatterySnapshot? {
        snapshot
    }
}
