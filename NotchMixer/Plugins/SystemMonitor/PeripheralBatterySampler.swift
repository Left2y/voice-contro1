import Foundation
import IOKit
import IOKit.ps
import os

enum PeripheralBatterySampler {
    private static let cacheTTL: TimeInterval = 30
    private static let cacheLock = OSAllocatedUnfairLock<(uptime: TimeInterval, items: [PeripheralBatterySnapshot])?>(initialState: nil)

    static func sample(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [PeripheralBatterySnapshot] {
        if let cached = cacheLock.withLock({ $0 }), (uptime - cached.uptime) < cacheTTL {
            return cached.items
        }

        var merged: [String: PeripheralBatterySnapshot] = [:]
        for service in ["AppleDeviceManagementHIDEventService", "IOHIDDevice"] {
            for props in MachIOKit.matchingProperties(for: service) {
                if let snap = parseDeviceProperties(props) { merge(snap, into: &merged) }
            }
        }
        for desc in MachIOKit.powerSourceDescriptions() {
            if let snap = parsePowerSourceProperties(desc) { merge(snap, into: &merged) }
        }

        let sorted = merged.values.sorted {
            $0.kind != $1.kind ? $0.kind.rawValue < $1.kind.rawValue : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        cacheLock.withLock { $0 = (uptime, sorted) }
        return sorted
    }

    static func parseDeviceProperties(_ properties: [String: Any]) -> PeripheralBatterySnapshot? {
        let left = normalizedPercent(properties["BatteryPercentLeft"])
        let right = normalizedPercent(properties["BatteryPercentRight"])
        let caseLevel = normalizedPercent(properties["BatteryPercentCase"])
        let single = normalizedPercent(properties["BatteryPercent"])
            ?? normalizedPercent(properties["BatteryPercentSingle"])
            ?? normalizedPercent(properties["BatteryPercentCombined"])
        guard left != nil || right != nil || caseLevel != nil || single != nil else { return nil }

        let rawName = (properties["Product"] as? String) ?? (properties["DeviceName"] as? String) ?? (properties["Name"] as? String) ?? ""
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "无线外设" : trimmed
        let hasSub = left != nil || right != nil || caseLevel != nil
        let subLevels: PeripheralBatterySnapshot.SubLevels? = hasSub ? .init(leftPercent: left, rightPercent: right, casePercent: caseLevel) : nil

        let overallPercent: Int
        if let single {
            overallPercent = single
        } else {
            let ears = [left, right].compactMap { $0 }
            if !ears.isEmpty { overallPercent = ears.reduce(0, +) / ears.count }
            else if let caseLevel { overallPercent = caseLevel }
            else { return nil }
        }

        let kind = classifyKind(name: name, properties: properties, hasAirPodsSubLevels: hasSub)
        let id: String
        if let addr = (properties["DeviceAddress"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !addr.isEmpty {
            id = "addr:\(addr.lowercased())"
        } else if let serial = (properties["SerialNumber"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !serial.isEmpty {
            id = "sn:\(serial.lowercased())"
        } else {
            id = "name:\(kind.rawValue):\(name.lowercased())"
        }

        return PeripheralBatterySnapshot(id: id, name: name, kind: kind, percent: overallPercent, subLevels: subLevels)
    }

    static func parsePowerSourceProperties(_ desc: [String: Any]) -> PeripheralBatterySnapshot? {
        guard (desc[kIOPSTypeKey] as? String) != kIOPSInternalBatteryType,
              let current = desc[kIOPSCurrentCapacityKey] as? Int,
              let maxCap = desc[kIOPSMaxCapacityKey] as? Int, maxCap > 0 else { return nil }

        let pct = min(max(Int((Double(current) / Double(maxCap) * 100.0).rounded()), 0), 100)
        let rawName = (desc[kIOPSNameKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = rawName?.isEmpty == false ? rawName! : "外设电池"
        let kind = classifyKind(name: name, properties: desc, hasAirPodsSubLevels: false)
        let psID = (desc[kIOPSPowerSourceIDKey] as? NSNumber)?.stringValue ?? (desc[kIOPSPowerSourceIDKey] as? String)
        let serial = (desc[kIOPSHardwareSerialNumberKey] as? String) ?? psID ?? name.lowercased()
        return PeripheralBatterySnapshot(id: "ps:\(serial)", name: name, kind: kind, percent: pct, subLevels: nil)
    }

    private static func classifyKind(name: String, properties: [String: Any], hasAirPodsSubLevels: Bool) -> PeripheralBatterySnapshot.Kind {
        let lower = name.lowercased()
        if hasAirPodsSubLevels || lower.contains("airpods") { return .airPods }
        if lower.contains("headphone") || lower.contains("beats") || lower.contains("headset") || lower.contains("ear") { return .headphones }
        if lower.contains("trackpad") { return .trackpad }
        if lower.contains("mouse") { return .mouse }
        if lower.contains("keyboard") { return .keyboard }
        if lower.contains("controller") || lower.contains("dualsense") || lower.contains("gamepad") || lower.contains("xbox") { return .gamepad }
        if MachIOKit.intValue(properties["PrimaryUsagePage"]) == 1 {
            switch MachIOKit.intValue(properties["PrimaryUsage"]) {
            case 2: return .mouse
            case 5: return .gamepad
            case 6: return .keyboard
            default: break
            }
        }
        return .accessory
    }

    private static func merge(_ candidate: PeripheralBatterySnapshot, into map: inout [String: PeripheralBatterySnapshot]) {
        guard let existing = map[candidate.id] else { map[candidate.id] = candidate; return }
        let sub = PeripheralBatterySnapshot.SubLevels(
            leftPercent: candidate.subLevels?.leftPercent ?? existing.subLevels?.leftPercent,
            rightPercent: candidate.subLevels?.rightPercent ?? existing.subLevels?.rightPercent,
            casePercent: candidate.subLevels?.casePercent ?? existing.subLevels?.casePercent
        )
        let hasAny = sub.leftPercent != nil || sub.rightPercent != nil || sub.casePercent != nil
        map[candidate.id] = PeripheralBatterySnapshot(
            id: existing.id,
            name: existing.name.count >= candidate.name.count ? existing.name : candidate.name,
            kind: existing.kind == .accessory ? candidate.kind : existing.kind,
            percent: max(existing.percent, candidate.percent),
            subLevels: hasAny ? sub : nil
        )
    }

    private static func normalizedPercent(_ any: Any?) -> Int? {
        guard let v = MachIOKit.intValue(any), (0...100).contains(v) else { return nil }
        return v
    }
}
