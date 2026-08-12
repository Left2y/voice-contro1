import Foundation

struct OutputDeviceBatterySnapshot: Equatable, Sendable {
    let mainPercentage: Int?
    let leftPercentage: Int?
    let rightPercentage: Int?
    let casePercentage: Int?

    var displayPercentage: Int? {
        if let mainPercentage {
            return mainPercentage
        }
        let earbudValues = [leftPercentage, rightPercentage].compactMap { $0 }
        return earbudValues.min()
    }

    var compactLabel: String? {
        displayPercentage.map { "\($0)%" }
    }

    var detailLabel: String? {
        let components = [
            leftPercentage.map { "左 \($0)%" },
            rightPercentage.map { "右 \($0)%" },
            casePercentage.map { "盒 \($0)%" }
        ].compactMap { $0 }
        if !components.isEmpty {
            return components.joined(separator: " · ")
        }
        return compactLabel
    }

    var systemImageName: String {
        switch displayPercentage ?? 0 {
        case 76...:
            "battery.100percent"
        case 51...:
            "battery.75percent"
        case 26...:
            "battery.50percent"
        case 1...:
            "battery.25percent"
        default:
            "battery.0percent"
        }
    }
}

protocol OutputDeviceBatteryProviding: Sendable {
    func battery(
        for device: HALAudioOutputDevice.Snapshot
    ) async -> OutputDeviceBatterySnapshot?
}

struct NullOutputDeviceBatteryProvider: OutputDeviceBatteryProviding {
    func battery(
        for device: HALAudioOutputDevice.Snapshot
    ) async -> OutputDeviceBatterySnapshot? {
        nil
    }
}

enum OutputDeviceBatteryProviderFactory {
    static func makeDefault() -> any OutputDeviceBatteryProviding {
        if NotchMixerRuntime.isRunningTests {
            return NullOutputDeviceBatteryProvider()
        }
        return SystemProfilerOutputDeviceBatteryProvider()
    }
}

struct SystemProfilerOutputDeviceBatteryProvider: OutputDeviceBatteryProviding {
    func battery(
        for device: HALAudioOutputDevice.Snapshot
    ) async -> OutputDeviceBatterySnapshot? {
        guard device.supportsAccessoryBattery else { return nil }
        let propertyList = await Self.bluetoothPropertyList()
        guard !Task.isCancelled, let propertyList else { return nil }
        return OutputDeviceBatteryParser.battery(
            forDeviceNamed: device.name,
            in: propertyList.value
        )
    }

    private static func bluetoothPropertyList() async -> AnySendableBox? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
                process.arguments = [
                    "SPBluetoothDataType",
                    "-xml",
                    "-detailLevel",
                    "full"
                ]
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice

                do {
                    try process.run()
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0,
                          let value = try? PropertyListSerialization.propertyList(
                              from: data,
                              options: [],
                              format: nil
                          ) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: AnySendableBox(value))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

/// A property-list value crosses from the utility queue back to the caller.
/// `PropertyListSerialization` only produces immutable scalar/container values
/// here, but its Objective-C `Any` return type cannot express Sendable.
private struct AnySendableBox: @unchecked Sendable {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }
}

enum OutputDeviceBatteryParser {
    private static let mainKey = "device_batteryLevelMain"
    private static let leftKey = "device_batteryLevelLeft"
    private static let rightKey = "device_batteryLevelRight"
    private static let caseKey = "device_batteryLevelCase"

    static func battery(
        forDeviceNamed deviceName: String,
        in propertyList: Any
    ) -> OutputDeviceBatterySnapshot? {
        let normalizedName = normalize(deviceName)
        guard !normalizedName.isEmpty,
              let details = connectedDeviceDetails(
                  named: normalizedName,
                  in: propertyList
              ) else {
            return nil
        }

        let snapshot = OutputDeviceBatterySnapshot(
            mainPercentage: percentage(details[mainKey]),
            leftPercentage: percentage(details[leftKey]),
            rightPercentage: percentage(details[rightKey]),
            casePercentage: percentage(details[caseKey])
        )
        guard snapshot.displayPercentage != nil else { return nil }
        return snapshot
    }

    private static func connectedDeviceDetails(
        named normalizedName: String,
        in value: Any
    ) -> [String: Any]? {
        if let dictionary = value as? [String: Any] {
            if let connected = dictionary["device_connected"] as? [Any] {
                for entry in connected {
                    guard let devices = entry as? [String: Any] else { continue }
                    for (name, details) in devices
                    where normalize(name) == normalizedName {
                        return details as? [String: Any]
                    }
                }
            }
            for nested in dictionary.values {
                if let match = connectedDeviceDetails(
                    named: normalizedName,
                    in: nested
                ) {
                    return match
                }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let match = connectedDeviceDetails(
                    named: normalizedName,
                    in: nested
                ) {
                    return match
                }
            }
        }
        return nil
    }

    private static func percentage(_ value: Any?) -> Int? {
        let parsed: Int?
        switch value {
        case let number as NSNumber:
            parsed = number.intValue
        case let string as String:
            parsed = Int(string.filter(\.isNumber))
        default:
            parsed = nil
        }
        guard let parsed, (0...100).contains(parsed) else { return nil }
        return parsed
    }

    private static func normalize(_ name: String) -> String {
        name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
