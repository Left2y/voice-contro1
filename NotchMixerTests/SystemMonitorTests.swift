import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import NotchMixer

final class SystemMonitorTests: XCTestCase {

    // MARK: - CPU Delta & P/E Core Cluster Splitting

    func testCPUDeltaSplitsEfficiencyAndPerformanceClustersOnAppleSilicon() {
        // Apple Silicon enumerates E-cores (hw.perflevel1) first, then P-cores (hw.perflevel0).
        let topology = CPUClusterTopology(performanceCoreCount: 4, efficiencyCoreCount: 4)
        let previous = (0..<8).map { _ in
            CPUCoreRawTicks(user: 100, system: 50, idle: 850, nice: 0)
        }
        let current: [CPUCoreRawTicks] = [
            // 4 Efficiency cores: 20% busy (15 user + 5 sys out of 100 ticks)
            CPUCoreRawTicks(user: 115, system: 55, idle: 930, nice: 0),
            CPUCoreRawTicks(user: 115, system: 55, idle: 930, nice: 0),
            CPUCoreRawTicks(user: 115, system: 55, idle: 930, nice: 0),
            CPUCoreRawTicks(user: 115, system: 55, idle: 930, nice: 0),
            // 4 Performance cores: 60% busy (50 user + 10 sys out of 100 ticks)
            CPUCoreRawTicks(user: 150, system: 60, idle: 890, nice: 0),
            CPUCoreRawTicks(user: 150, system: 60, idle: 890, nice: 0),
            CPUCoreRawTicks(user: 150, system: 60, idle: 890, nice: 0),
            CPUCoreRawTicks(user: 150, system: 60, idle: 890, nice: 0)
        ]

        let snapshot = MachCPUSampler.calculateDelta(
            previous: previous,
            current: current,
            topology: topology
        )

        XCTAssertEqual(snapshot.efficiencyCores.count, 4)
        XCTAssertEqual(snapshot.performanceCores.count, 4)
        XCTAssertEqual(snapshot.efficiencyAveragePercent ?? -1, 20.0, accuracy: 0.01)
        XCTAssertEqual(snapshot.performanceAveragePercent ?? -1, 60.0, accuracy: 0.01)
        XCTAssertEqual(snapshot.totalPercent, 40.0, accuracy: 0.01)
        XCTAssertEqual(snapshot.userPercent, 32.5, accuracy: 0.01)
        XCTAssertEqual(snapshot.systemPercent, 7.5, accuracy: 0.01)
        XCTAssertEqual(snapshot.idlePercent, 60.0, accuracy: 0.01)
    }

    func testCPUDeltaHandlesUInt32CounterWrapAroundAndUniformCluster() {
        let topology = CPUClusterTopology(performanceCoreCount: 2, efficiencyCoreCount: 0)
        let previous = [
            CPUCoreRawTicks(user: UInt32.max - 9, system: 10, idle: 100, nice: 0),
            CPUCoreRawTicks(user: 50, system: 10, idle: 100, nice: 0)
        ]
        // Core 0 wraps past UInt32.max by 20 ticks (delta user = 30), + 10 sys + 60 idle = 100 total -> 40%.
        // Core 1 has zero delta -> 0%.
        let current = [
            CPUCoreRawTicks(user: 20, system: 20, idle: 160, nice: 0),
            CPUCoreRawTicks(user: 50, system: 10, idle: 100, nice: 0)
        ]

        let snapshot = MachCPUSampler.calculateDelta(
            previous: previous,
            current: current,
            topology: topology
        )

        XCTAssertEqual(snapshot.performanceCores.count, 2)
        XCTAssertTrue(snapshot.efficiencyCores.isEmpty)
        XCTAssertEqual(snapshot.performanceCores[0], 40.0, accuracy: 0.01)
        XCTAssertEqual(snapshot.performanceCores[1], 0.0, accuracy: 0.01)
        XCTAssertEqual(snapshot.totalPercent, 40.0, accuracy: 0.01)
    }

    // MARK: - Memory Pressure Mapping

    func testMemorySnapshotAndKernelPressureLevelMapping() {
        let pageSize: UInt64 = 16_384
        let totalRAM: UInt64 = 16 * 1_073_741_824

        let baseStats = RawMemoryStatistics(
            activePages: 300_000,
            inactivePages: 100_000,
            wirePages: 150_000,
            freePages: 80_000,
            compressorPages: 120_000,
            internalPages: 360_000,
            purgeablePages: 40_000,
            pageSizeBytes: pageSize,
            totalPhysicalBytes: totalRAM,
            swapUsedBytes: 2_147_483_648,
            swapTotalBytes: 4_294_967_296,
            kernelPressureLevel: 2
        )

        let warningSnapshot = MachMemorySampler.calculateMemorySnapshot(baseStats)
        XCTAssertEqual(warningSnapshot.pressure, .warning)
        XCTAssertEqual(warningSnapshot.wiredBytes, 150_000 * pageSize)
        XCTAssertEqual(warningSnapshot.compressedBytes, 120_000 * pageSize)
        XCTAssertEqual(
            warningSnapshot.usedBytes,
            (360_000 - 40_000 + 150_000 + 120_000) * pageSize
        )
        XCTAssertEqual(warningSnapshot.swapUsedBytes, 2_147_483_648)

        XCTAssertEqual(
            MachMemorySampler.mapPressureLevel(kernelLevel: 1, usedRatio: 0.95, swapRatio: 0.9),
            .normal
        )
        XCTAssertEqual(
            MachMemorySampler.mapPressureLevel(kernelLevel: 2, usedRatio: 0.4, swapRatio: 0.1),
            .warning
        )
        XCTAssertEqual(
            MachMemorySampler.mapPressureLevel(kernelLevel: 4, usedRatio: 0.5, swapRatio: 0.2),
            .critical
        )
        XCTAssertEqual(
            MachMemorySampler.mapPressureLevel(kernelLevel: nil, usedRatio: 0.92, swapRatio: 0.2),
            .critical
        )
        XCTAssertEqual(
            MachMemorySampler.mapPressureLevel(kernelLevel: nil, usedRatio: 0.80, swapRatio: 0.1),
            .warning
        )
    }

    // MARK: - Network Tunnel Deduplication

    func testNetworkDeduplicationAvoidsDoubleCountingFullTunnelVPNAndEn0() {
        let prev: [String: NetworkInterfaceCounter] = [
            "en0": NetworkInterfaceCounter(
                name: "en0",
                isUp: true,
                isLoopback: false,
                isPointToPoint: false,
                hasRoutableIP: true,
                rxBytes: 1_000_000,
                txBytes: 500_000
            ),
            "utun3": NetworkInterfaceCounter(
                name: "utun3",
                isUp: true,
                isLoopback: false,
                isPointToPoint: true,
                hasRoutableIP: true,
                rxBytes: 2_000_000,
                txBytes: 800_000
            ),
            "lo0": NetworkInterfaceCounter(
                name: "lo0",
                isUp: true,
                isLoopback: true,
                isPointToPoint: false,
                hasRoutableIP: false,
                rxBytes: 5_000_000,
                txBytes: 5_000_000
            )
        ]

        // Both en0 (outer encrypted traffic) and utun3 (inner payload) climb by ~10 MB/s rx, ~2 MB/s tx.
        let curr: [String: NetworkInterfaceCounter] = [
            "en0": NetworkInterfaceCounter(
                name: "en0",
                isUp: true,
                isLoopback: false,
                isPointToPoint: false,
                hasRoutableIP: true,
                rxBytes: 11_400_000,
                txBytes: 2_600_000
            ),
            "utun3": NetworkInterfaceCounter(
                name: "utun3",
                isUp: true,
                isLoopback: false,
                isPointToPoint: true,
                hasRoutableIP: true,
                rxBytes: 12_000_000,
                txBytes: 2_800_000
            ),
            "lo0": NetworkInterfaceCounter(
                name: "lo0",
                isUp: true,
                isLoopback: true,
                isPointToPoint: false,
                hasRoutableIP: false,
                rxBytes: 50_000_000,
                txBytes: 50_000_000
            )
        ]

        let fullTunnel = MachNetworkSampler.deduplicateDeltas(
            previous: prev,
            current: curr,
            defaultRouteInterface: "utun3"
        )
        XCTAssertEqual(fullTunnel.downloadBytesDelta, 10_000_000)
        XCTAssertEqual(fullTunnel.uploadBytesDelta, 2_000_000)
        XCTAssertEqual(fullTunnel.activeInterfaceName, "utun3")
        XCTAssertTrue(fullTunnel.isTunnelDeduplicated)

        // Split-tunnel proxy where default route stays on en0 while utun3 mirrors proxy bytes:
        // physical en0 already accounts for wire throughput without double counting utun3.
        let splitTunnel = MachNetworkSampler.deduplicateDeltas(
            previous: prev,
            current: curr,
            defaultRouteInterface: "en0"
        )
        XCTAssertEqual(splitTunnel.downloadBytesDelta, 10_400_000)
        XCTAssertEqual(splitTunnel.uploadBytesDelta, 2_100_000)
        XCTAssertEqual(splitTunnel.activeInterfaceName, "en0")
        XCTAssertTrue(splitTunnel.isTunnelDeduplicated)
    }

    func testNetworkCounterHandles32BitWrapAroundAndIgnoresAWDL() {
        let delta = MachNetworkSampler.wrappingCounterDelta(
            previous: UInt64(UInt32.max) - 99,
            current: 900
        )
        XCTAssertEqual(delta, 1_000)

        let prev: [String: NetworkInterfaceCounter] = [
            "en0": NetworkInterfaceCounter(
                name: "en0", isUp: true, isLoopback: false, isPointToPoint: false,
                hasRoutableIP: true, rxBytes: 100, txBytes: 100
            ),
            "awdl0": NetworkInterfaceCounter(
                name: "awdl0", isUp: true, isLoopback: false, isPointToPoint: false,
                hasRoutableIP: false, rxBytes: 100, txBytes: 100
            )
        ]
        let curr: [String: NetworkInterfaceCounter] = [
            "en0": NetworkInterfaceCounter(
                name: "en0", isUp: true, isLoopback: false, isPointToPoint: false,
                hasRoutableIP: true, rxBytes: 1_100, txBytes: 600
            ),
            "awdl0": NetworkInterfaceCounter(
                name: "awdl0", isUp: true, isLoopback: false, isPointToPoint: false,
                hasRoutableIP: false, rxBytes: 99_100, txBytes: 99_100
            )
        ]

        let result = MachNetworkSampler.deduplicateDeltas(
            previous: prev,
            current: curr,
            defaultRouteInterface: "en0"
        )
        XCTAssertEqual(result.downloadBytesDelta, 1_000)
        XCTAssertEqual(result.uploadBytesDelta, 500)
        XCTAssertFalse(result.isTunnelDeduplicated)
    }

    // MARK: - Helper Process Folding & Whole-Machine CPU %

    func testProcessFoldingCombinesHelperProcessesIntoHostAppAndDetectsZombieHost() throws {
        let resolver = AudioProcessApplicationResolver(
            applicationLookup: { pid in
                switch pid {
                case 100:
                    return AudioProcessApplicationIdentity(bundleID: "company.thebrowser.dia", displayName: "Dia")
                case 101, 102:
                    return AudioProcessApplicationIdentity(bundleID: "company.thebrowser.browser.helper", displayName: "Dia Helper (Renderer)")
                case 200:
                    return AudioProcessApplicationIdentity(bundleID: "com.apple.Safari", displayName: "Safari")
                default:
                    return nil
                }
            },
            parentProcessLookup: { pid in
                (pid == 101 || pid == 102) ? 100 : nil
            },
            registeredApplicationLookup: { _ in nil },
            decoratedHostLookup: { _ in nil }
        )

        let rawSamples = [
            RawProcessTelemetrySample(
                pid: 100, parentPID: 1, uid: 501, processName: "Dia",
                bundleID: nil, cpuNanoseconds: 2_000_000_000, memoryBytes: 300_000_000, isZombie: false
            ),
            RawProcessTelemetrySample(
                pid: 101, parentPID: 100, uid: 501, processName: "Dia Helper",
                bundleID: nil, cpuNanoseconds: 4_000_000_000, memoryBytes: 500_000_000, isZombie: false
            ),
            RawProcessTelemetrySample(
                pid: 102, parentPID: 100, uid: 501, processName: "Dia Helper",
                bundleID: nil, cpuNanoseconds: 1_000_000_000, memoryBytes: 100_000_000, isZombie: true
            ),
            RawProcessTelemetrySample(
                pid: 200, parentPID: 1, uid: 501, processName: "Safari",
                bundleID: nil, cpuNanoseconds: 2_000_000_000, memoryBytes: 250_000_000, isZombie: false
            )
        ]

        let previousCPU: [pid_t: UInt64] = [
            100: 1_000_000_000,
            101: 1_000_000_000,
            102: 1_000_000_000,
            200: 1_000_000_000
        ]

        // 1 second elapsed across 8 logical cores -> 8s total CPU capacity.
        // Dia consumed 1s + 3s + 0s = 4s => 50% whole-machine CPU.
        // Safari consumed 1s => 12.5% whole-machine CPU.
        let aggregated = AggregatedProcessSampler.aggregateProcesses(
            rawSamples,
            previousCPUNanosecondsByPID: previousCPU,
            elapsedSeconds: 1.0,
            logicalCoreCount: 8,
            resolveIdentity: { raw in
                resolver.resolve(processID: raw.pid, audioBundleID: raw.bundleID)
            }
        )

        XCTAssertEqual(aggregated.count, 2)
        let dia = try XCTUnwrap(aggregated.first(where: { $0.bundleID == "company.thebrowser.dia" }))
        XCTAssertEqual(dia.displayName, "Dia")
        XCTAssertEqual(dia.processCount, 3)
        XCTAssertEqual(dia.pids, [100, 101, 102])
        XCTAssertEqual(dia.memoryBytes, 900_000_000)
        XCTAssertEqual(dia.cpuPercent, 50.0, accuracy: 0.01)
        XCTAssertTrue(dia.isZombieHost)

        let safari = try XCTUnwrap(aggregated.first(where: { $0.bundleID == "com.apple.Safari" }))
        XCTAssertEqual(safari.cpuPercent, 12.5, accuracy: 0.01)
        XCTAssertFalse(safari.isZombieHost)
    }

    // MARK: - Rank Hysteresis Stability

    func testRankHysteresisPreventsOnePercentCPUJitterFromReorderingRows() {
        let initial = [
            makeApp(id: "app.a", name: "App A", cpu: 15.0, memMB: 300),
            makeApp(id: "app.b", name: "App B", cpu: 12.0, memMB: 200)
        ]
        let firstOrder = AggregatedProcessSampler.stabilizeRanking(
            initial,
            previousOrder: [],
            sortMode: .cpu
        )
        XCTAssertEqual(firstOrder.map(\.id), ["app.a", "app.b"])

        // App B edges ahead by 1.0% (within 1.5% hysteresis band) -> MUST NOT swap!
        let jittered = [
            makeApp(id: "app.a", name: "App A", cpu: 13.0, memMB: 300),
            makeApp(id: "app.b", name: "App B", cpu: 14.0, memMB: 200)
        ]
        let stabilized = AggregatedProcessSampler.stabilizeRanking(
            jittered,
            previousOrder: firstOrder.map(\.id),
            sortMode: .cpu
        )
        XCTAssertEqual(stabilized.map(\.id), ["app.a", "app.b"])

        // App B pulls ahead by 2.0% (> 1.5% threshold) -> MUST swap!
        let decisive = [
            makeApp(id: "app.a", name: "App A", cpu: 13.0, memMB: 300),
            makeApp(id: "app.b", name: "App B", cpu: 15.0, memMB: 200)
        ]
        let reordered = AggregatedProcessSampler.stabilizeRanking(
            decisive,
            previousOrder: stabilized.map(\.id),
            sortMode: .cpu
        )
        XCTAssertEqual(reordered.map(\.id), ["app.b", "app.a"])
    }

    func testRankHysteresisPreventsSmallMemoryJitterWithin32MBFromReordering() {
        let previousOrder = ["app.a", "app.b"]

        // 20 MB diff (<= 32 MB) -> keeps previous order.
        let smallDelta = [
            makeApp(id: "app.a", name: "App A", cpu: 5.0, memMB: 500),
            makeApp(id: "app.b", name: "App B", cpu: 5.0, memMB: 520)
        ]
        let kept = AggregatedProcessSampler.stabilizeRanking(
            smallDelta,
            previousOrder: previousOrder,
            sortMode: .memory
        )
        XCTAssertEqual(kept.map(\.id), ["app.a", "app.b"])

        // 40 MB diff (> 32 MB) -> swaps order.
        let largeDelta = [
            makeApp(id: "app.a", name: "App A", cpu: 5.0, memMB: 500),
            makeApp(id: "app.b", name: "App B", cpu: 5.0, memMB: 540)
        ]
        let swapped = AggregatedProcessSampler.stabilizeRanking(
            largeDelta,
            previousOrder: previousOrder,
            sortMode: .memory
        )
        XCTAssertEqual(swapped.map(\.id), ["app.b", "app.a"])
    }

    // MARK: - Safe Quit / Force Quit Guards

    func testSafeQuitRefusesProtectedAndForeignPIDsAndAllowsCurrentUserPIDs() {
        let terminator = MockProcessTerminator(
            owners: [1: 0, 999: 0, 5000: 501, 5001: 502],
            runningApps: [5000]
        )

        let finder = AggregatedAppUsage(
            id: "bundle:com.apple.finder",
            bundleID: "com.apple.finder",
            displayName: "Finder",
            cpuPercent: 1,
            memoryBytes: 100,
            pids: [5000],
            processCount: 1,
            isZombieHost: false
        )
        XCTAssertEqual(
            AggregatedProcessSampler.executeTermination(
                app: finder, force: false, currentUID: 501, selfPID: 999, terminator: terminator
            ),
            .failure(.protectedProcess)
        )

        let selfAndLaunchd = AggregatedAppUsage(
            id: "self",
            bundleID: "com.example.self",
            displayName: "Self",
            cpuPercent: 1,
            memoryBytes: 100,
            pids: [1, 999],
            processCount: 2,
            isZombieHost: false
        )
        XCTAssertEqual(
            AggregatedProcessSampler.executeTermination(
                app: selfAndLaunchd, force: false, currentUID: 501, selfPID: 999, terminator: terminator
            ),
            .failure(.protectedProcess)
        )

        let foreign = AggregatedAppUsage(
            id: "foreign",
            bundleID: "com.example.other",
            displayName: "Other",
            cpuPercent: 1,
            memoryBytes: 100,
            pids: [5001],
            processCount: 1,
            isZombieHost: false
        )
        XCTAssertEqual(
            AggregatedProcessSampler.executeTermination(
                app: foreign, force: true, currentUID: 501, selfPID: 999, terminator: terminator
            ),
            .failure(.foreignUserProcess)
        )

        let userApp = AggregatedAppUsage(
            id: "user",
            bundleID: "com.example.user",
            displayName: "UserApp",
            cpuPercent: 5,
            memoryBytes: 100,
            pids: [5000],
            processCount: 1,
            isZombieHost: false
        )
        XCTAssertEqual(
            AggregatedProcessSampler.executeTermination(
                app: userApp, force: false, currentUID: 501, selfPID: 999, terminator: terminator
            ),
            .success(1)
        )
    }

    // MARK: - Thermal Nil Fallback & Circuit Breaker

    func testThermalProbeNeverFakesZeroCelsiusAndTripsCircuitBreaker() async {
        // Sensor returning 0.0°C (bogus uncalibrated value) must sanitize to nil!
        let fakeZeroHardware = MockThermalHardware(gpu: nil, celsius: 0.0, delayNs: 0)
        let probe = ThermalSensorProbe(
            hardware: fakeZeroHardware,
            timeoutInterval: 0.1,
            circuitBreaker: ThermalCircuitBreaker(failureThreshold: 2, cooldownInterval: 30)
        )

        let disabled = await probe.probe(enabled: false, uptime: 100)
        XCTAssertNil(disabled.socCelsius)
        XCTAssertNil(disabled.gpuUsagePercent)

        let first = await probe.probe(enabled: true, uptime: 101)
        XCTAssertNil(first.socCelsius)
        let isOpenAfterOne = await probe.isCircuitOpen
        XCTAssertFalse(isOpenAfterOne)

        let second = await probe.probe(enabled: true, uptime: 102)
        XCTAssertNil(second.socCelsius)
        let isOpenAfterTwo = await probe.isCircuitOpen
        XCTAssertTrue(isOpenAfterTwo)

        // Ensure formatter also outputs "--" instead of "0°C" when nil/0.
        XCTAssertEqual(SystemTelemetryFormatter.celsius(nil), "--")
        XCTAssertEqual(SystemTelemetryFormatter.celsius(0), "--")
        XCTAssertEqual(SystemTelemetryFormatter.celsius(54.2), "54°C")

        // Valid sensor hardware produces sanitized readings when not tripped.
        let validProbe = ThermalSensorProbe(
            hardware: MockThermalHardware(gpu: 42.5, celsius: 58.3, delayNs: 0),
            timeoutInterval: 0.2
        )
        let valid = await validProbe.probe(enabled: true, uptime: 200)
        XCTAssertEqual(valid.socCelsius ?? -1, 58.3, accuracy: 0.01)
        XCTAssertEqual(valid.gpuUsagePercent ?? -1, 42.5, accuracy: 0.01)

        // Slow hardware exceeds timeout and triggers circuit breaker cleanly without faking 0°C.
        let slowProbe = ThermalSensorProbe(
            hardware: MockThermalHardware(gpu: 15.0, celsius: 64.0, delayNs: 250_000_000),
            timeoutInterval: 0.05,
            circuitBreaker: ThermalCircuitBreaker(failureThreshold: 1, cooldownInterval: 30)
        )
        let timedOut = await slowProbe.probe(enabled: true, uptime: 300)
        XCTAssertNil(timedOut.socCelsius)
        XCTAssertEqual(timedOut.gpuUsagePercent ?? -1, 15.0, accuracy: 0.01)
        let slowOpen = await slowProbe.isCircuitOpen
        XCTAssertTrue(slowOpen)
    }

    // MARK: - Peripheral & Power Property Parsing

    func testPeripheralBatteryParserHandlesAirPodsSubLevelsAndEmptyWhenMissing() {
        let airpods = PeripheralBatterySampler.parseDeviceProperties([
            "Product": "AirPods Pro",
            "DeviceAddress": "AA-BB-CC-DD-EE-FF",
            "BatteryPercentLeft": 85,
            "BatteryPercentRight": 95,
            "BatteryPercentCase": 60
        ])

        XCTAssertEqual(airpods?.name, "AirPods Pro")
        XCTAssertEqual(airpods?.kind, .airPods)
        XCTAssertEqual(airpods?.percent, 90)
        XCTAssertEqual(airpods?.subLevels?.leftPercent, 85)
        XCTAssertEqual(airpods?.subLevels?.rightPercent, 95)
        XCTAssertEqual(airpods?.subLevels?.casePercent, 60)

        let unrelatedDevice = PeripheralBatterySampler.parseDeviceProperties([
            "Product": "Generic USB Hub"
        ])
        XCTAssertNil(unrelatedDevice)
    }

    func testPowerPropertyParserHandlesAppleSiliconTelemetryAndMissingDesktopBattery() {
        let desktop = MachPowerSampler.parseBatteryProperties(nil, powerSourcePercent: nil)
        XCTAssertNil(desktop.systemWatts)
        XCTAssertNil(desktop.batteryPercent)
        XCTAssertNil(desktop.cycleCount)
        XCTAssertNil(desktop.healthPercent)

        let laptop = MachPowerSampler.parseBatteryProperties([
            "CurrentCapacity": 82,
            "MaxCapacity": 100,
            "NominalChargeCapacity": 4500,
            "DesignCapacity": 5000,
            "CycleCount": 112,
            "IsCharging": true,
            "ExternalConnected": true,
            "PowerTelemetryData": [
                "SystemLoad": 14_800
            ]
        ], powerSourcePercent: 82)

        XCTAssertEqual(laptop.systemWatts ?? -1, 14.8, accuracy: 0.01)
        XCTAssertEqual(laptop.batteryPercent, 82)
        XCTAssertEqual(laptop.cycleCount, 112)
        XCTAssertEqual(laptop.healthPercent, 90)
        XCTAssertTrue(laptop.isCharging)
    }

    // MARK: - Zero-Timer Visibility & Suspension Gating

    @MainActor
    func testStoreRunsZeroTimersWhenHiddenDisabledOrSuspendedAndUsesDefaultRunLoopMode() async {
        let suiteName = "com.cyleft.NotchMixer.SystemMonitorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(SystemMonitorStore.timerRunLoopMode, .default)
        XCTAssertNotEqual(SystemMonitorStore.timerRunLoopMode, .common)

        let sampler = MockSystemTelemetrySampler()
        let store = SystemMonitorStore(sampler: sampler, defaults: defaults)

        XCTAssertFalse(store.isTimerRunning)

        store.setActive(isVisible: true, isSelectedTab: true)
        XCTAssertTrue(store.isTimerRunning)

        // Switching to another tab stops the timer immediately.
        store.setActive(isVisible: true, isSelectedTab: false)
        XCTAssertFalse(store.isTimerRunning)

        // Selecting again restarts it; suspending during slider/menu tracking stops it.
        store.setActive(isVisible: true, isSelectedTab: true)
        XCTAssertTrue(store.isTimerRunning)

        store.setSuspended(true)
        XCTAssertFalse(store.isTimerRunning)

        store.setSuspended(false)
        XCTAssertTrue(store.isTimerRunning)

        // Disabling plugin tears down timer cleanly.
        store.setEnabled(false)
        XCTAssertFalse(store.isTimerRunning)

        // Re-enabling while hidden still keeps 0 timers; compact widget activates & tears down cleanly.
        store.setActive(isVisible: false, isSelectedTab: false)
        store.setEnabled(true)
        XCTAssertFalse(store.isTimerRunning)

        store.setCompactWidgetVisible(true)
        XCTAssertTrue(store.isTimerRunning)

        store.setCompactWidgetVisible(false)
        XCTAssertFalse(store.isTimerRunning)

        store.stop()
        XCTAssertFalse(store.isTimerRunning)
    }

    // MARK: - AlDente Power Flow & Battery Diagnostics

    func testPowerPropertyParserExtractsAlDenteChargingSplitAndCapacities() {
        let properties: [String: Any] = [
            "BatteryInstalled": true,
            "ExternalConnected": true,
            "IsCharging": true,
            "CurrentCapacity": 84,
            "MaxCapacity": 100,
            "DesignCapacity": 6075,
            "NominalChargeCapacity": 5402,
            "CycleCount": 105,
            "DesignCycleCount9C": 1000,
            "Voltage": 12655,
            "InstantAmperage": 2430,
            "AvgTimeToFull": 53,
            "AvgTimeToEmpty": 65535,
            "TimeRemaining": 53,
            "Serial": "F8Y3227H0XQQ1LTAP",
            "BatteryData": [
                "DesignCapacity": 6075,
                "FullChargeCapacity": 5252,
                "NominalChargeCapacity": 5402,
                "RemainingCapacity": 4412,
                "BatteryPower": 30630
            ],
            "PowerTelemetryData": [
                "SystemPowerIn": 42017,
                "SystemLoad": 11520,
                "BatteryPower": 30630,
                "SystemVoltageIn": 19175,
                "SystemCurrentIn": 2191
            ],
            "AdapterDetails": [
                "Watts": 45,
                "AdapterVoltage": 20000,
                "Current": 2240
            ]
        ]

        let parsed = MachPowerSampler.parseBatteryProperties(
            properties,
            powerSourcePercent: 84,
            isLowPowerMode: false
        )
        XCTAssertTrue(parsed.batteryInstalled)
        XCTAssertTrue(parsed.isPluggedIn)
        XCTAssertTrue(parsed.isCharging)
        XCTAssertEqual(parsed.batteryPercent, 84)
        XCTAssertEqual(parsed.healthPercent, 89)
        XCTAssertEqual(parsed.designCapacityMAh, 6075)
        XCTAssertEqual(parsed.fullChargeCapacityMAh, 5252)
        XCTAssertEqual(parsed.nominalChargeCapacityMAh, 5402)
        XCTAssertEqual(parsed.remainingCapacityMAh, 4412)
        XCTAssertEqual(parsed.cycleCount, 105)
        XCTAssertEqual(parsed.designCycleCount, 1000)
        XCTAssertEqual(parsed.batteryCondition, "Normal")
        XCTAssertEqual(parsed.batterySerial, "F8Y3227H0XQQ1LTAP")
        XCTAssertEqual(parsed.timeToFullMinutes, 53)
        XCTAssertNil(parsed.timeToEmptyMinutes)
        XCTAssertEqual(parsed.adapterRatedWatts, 45)
        XCTAssertEqual(parsed.systemPowerInWatts ?? 0, 42.017, accuracy: 0.01)
        XCTAssertEqual(parsed.systemLoadWatts ?? 0, 11.520, accuracy: 0.01)
        XCTAssertEqual(parsed.batteryPowerWatts ?? 0, 30.630, accuracy: 0.01)
        XCTAssertEqual(parsed.batteryVoltageVolts ?? 0, 12.655, accuracy: 0.001)
        XCTAssertEqual(parsed.batteryAmps ?? 0, 2.43, accuracy: 0.001)
        XCTAssertEqual(parsed.adapterVoltageVolts ?? 0, 19.175, accuracy: 0.001)
        XCTAssertEqual(parsed.adapterCurrentAmps ?? 0, 2.191, accuracy: 0.001)
        XCTAssertEqual(parsed.adapterInputWatts ?? 0, 42.017, accuracy: 0.01)

        let snapshot = makePowerSnapshot(from: parsed, batteryTemp: 31.9)
        XCTAssertEqual(snapshot.flowMode, .charging)
        XCTAssertEqual(snapshot.maxCapacityPercent, 86)
        XCTAssertEqual(snapshot.nominalCapacityPercent, 89)
        let split = snapshot.sankeySplitFractions
        XCTAssertEqual(split.primary + split.secondary, 1.0, accuracy: 0.0001)
        XCTAssertGreaterThan(split.primary, 0.70)
        XCTAssertLessThanOrEqual(split.primary, 0.82)
        XCTAssertEqual(snapshot.batteryTemperatureCelsius ?? 0, 31.9, accuracy: 0.01)
    }

    func testPowerPropertyParserHandlesSigned64BitDischargeAndTimeRemaining() {
        let twoCompNegativeCurrent = NSNumber(value: UInt64(bitPattern: Int64(-1850)))
        let properties: [String: Any] = [
            "BatteryInstalled": true,
            "ExternalConnected": false,
            "IsCharging": false,
            "CurrentCapacity": 64,
            "MaxCapacity": 100,
            "Voltage": 11800,
            "InstantAmperage": twoCompNegativeCurrent,
            "AvgTimeToFull": 65535,
            "AvgTimeToEmpty": 195
        ]

        let parsed = MachPowerSampler.parseBatteryProperties(
            properties,
            powerSourcePercent: nil,
            isLowPowerMode: true
        )
        XCTAssertEqual(parsed.batteryAmps ?? 0, -1.85, accuracy: 0.001)
        XCTAssertEqual(parsed.batteryPowerWatts ?? 0, -21.83, accuracy: 0.02)
        XCTAssertEqual(parsed.systemWatts ?? 0, 21.83, accuracy: 0.02)
        XCTAssertEqual(parsed.timeToEmptyMinutes, 195)
        XCTAssertNil(parsed.timeToFullMinutes)
        XCTAssertTrue(parsed.isLowPowerMode)
        XCTAssertNil(parsed.adapterRatedWatts)
        XCTAssertNil(parsed.adapterInputWatts)

        let snapshot = makePowerSnapshot(from: parsed)
        XCTAssertEqual(snapshot.flowMode, .batteryOnly)
        XCTAssertEqual(snapshot.sankeySplitFractions.primary, 1.0, accuracy: 0.0001)
    }

    func testPowerPropertyParserClassifiesAdapterOnlyAndHybridModes() {
        let passthroughProps: [String: Any] = [
            "BatteryInstalled": true,
            "ExternalConnected": true,
            "IsCharging": false,
            "CurrentCapacity": 80,
            "MaxCapacity": 100,
            "Voltage": 12400,
            "InstantAmperage": 0,
            "PowerTelemetryData": [
                "SystemPowerIn": 12000,
                "SystemLoad": 12000,
                "BatteryPower": 0
            ],
            "AdapterDetails": ["Watts": 45]
        ]
        let passthrough = makePowerSnapshot(
            from: MachPowerSampler.parseBatteryProperties(passthroughProps, powerSourcePercent: 80)
        )
        XCTAssertEqual(passthrough.flowMode, .adapterOnly)

        let hybridProps: [String: Any] = [
            "BatteryInstalled": true,
            "ExternalConnected": true,
            "IsCharging": false,
            "CurrentCapacity": 80,
            "MaxCapacity": 100,
            "Voltage": 12000,
            "InstantAmperage": NSNumber(value: UInt64(bitPattern: Int64(-900))),
            "PowerTelemetryData": [
                "SystemPowerIn": 30000,
                "SystemLoad": 40800
            ],
            "AdapterDetails": ["Watts": 30]
        ]
        let hybrid = makePowerSnapshot(
            from: MachPowerSampler.parseBatteryProperties(hybridProps, powerSourcePercent: 80)
        )
        XCTAssertEqual(hybrid.flowMode, .adapterPlusBattery)
        XCTAssertEqual(hybrid.sankeySplitFractions.primary + hybrid.sankeySplitFractions.secondary, 1.0, accuracy: 0.0001)
    }

    func testThermalProbeReturnsBatteryCelsiusAndFiltersBogusZero() async {
        let validProbe = ThermalSensorProbe(
            hardware: MockThermalHardware(gpu: 22, celsius: 54.2, delayNs: 0, batteryCelsius: 31.9),
            timeoutInterval: 0.25
        )
        let validThermal = await validProbe.probe(enabled: true, uptime: 10)
        XCTAssertEqual(validThermal.socCelsius ?? 0, 54.2, accuracy: 0.01)
        XCTAssertEqual(validThermal.batteryCelsius ?? 0, 31.9, accuracy: 0.01)

        let zeroBatteryProbe = ThermalSensorProbe(
            hardware: MockThermalHardware(gpu: 10, celsius: 48.0, delayNs: 0, batteryCelsius: 0.0),
            timeoutInterval: 0.25
        )
        let filteredThermal = await zeroBatteryProbe.probe(enabled: true, uptime: 10)
        XCTAssertEqual(filteredThermal.socCelsius ?? 0, 48.0, accuracy: 0.01)
        XCTAssertNil(filteredThermal.batteryCelsius)
    }

    @MainActor
    func testSystemMonitorStoreFiltersHighEnergyAppsAndResetsPowerDetailOnDisable() async {
        let defaults = UserDefaults(suiteName: "com.cyleft.notch-mixer.tests.\(UUID().uuidString)")!
        let store = SystemMonitorStore(sampler: RichPowerMockSampler(), defaults: defaults)
        store.setActive(isVisible: true, isSelectedTab: true)

        try? await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(store.highEnergyApps.map(\.displayName), ["Xcode", "Final Cut Pro"])
        XCTAssertEqual(store.snapshot.power.flowMode, .charging)

        store.isShowingPowerDetail = true
        store.setEnabled(false)
        XCTAssertFalse(store.isShowingPowerDetail)
        store.stop()
    }

    @MainActor
    func testSystemMonitorTabViewRendersOverviewAndAlDenteDetailInFrozenBounds() async {
        let defaults = UserDefaults(suiteName: "com.cyleft.notch-mixer.tests.\(UUID().uuidString)")!
        let store = SystemMonitorStore(sampler: RichPowerMockSampler(), defaults: defaults)
        store.setActive(isVisible: true, isSelectedTab: true)
        try? await Task.sleep(for: .milliseconds(80))

        let host = NSHostingView(rootView: SystemMonitorTabView(store: store))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 464)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 464),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertGreaterThanOrEqual(host.bounds.width, 600)
        XCTAssertGreaterThanOrEqual(host.bounds.height, 464)

        store.isShowingPowerDetail = true
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertGreaterThanOrEqual(host.bounds.width, 600)
        XCTAssertGreaterThanOrEqual(host.bounds.height, 464)

        store.isShowingPowerDetail = false
        window.orderOut(nil)
        store.stop()
    }

    @MainActor
    func testHostedScrollViewScrollerSuppressorEliminatesLegacyScrollerWidth() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 200))
        let scrollView = NSScrollView(frame: container.bounds)
        let documentView = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 800))
        scrollView.documentView = documentView
        scrollView.scrollerStyle = .legacy
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.tile()
        container.addSubview(scrollView)

        XCTAssertLessThan(scrollView.contentView.frame.width, scrollView.frame.width)

        let firstPassMutations = HostedScrollViewScrollerSuppressor.suppressLegacyScrollers(in: container)
        XCTAssertEqual(firstPassMutations, 1)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
        XCTAssertFalse(scrollView.hasVerticalScroller)
        XCTAssertFalse(scrollView.hasHorizontalScroller)
        XCTAssertTrue(scrollView.autohidesScrollers)
        XCTAssertEqual(scrollView.contentView.frame.width, scrollView.frame.width, accuracy: 0.5)

        let secondPassMutations = HostedScrollViewScrollerSuppressor.suppressLegacyScrollers(in: container)
        XCTAssertEqual(secondPassMutations, 0)
    }

    @MainActor
    func testSystemMonitorScrollViewsNeverReserveLegacyScrollbarWidth() async {
        let suiteName = "com.cyleft.notch-mixer.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SystemMonitorStore(sampler: RichPowerMockSampler(), defaults: defaults)
        store.setActive(isVisible: true, isSelectedTab: true)
        try? await Task.sleep(for: .milliseconds(80))

        let host = MenuBarPanelHostingView(
            rootView: SystemMonitorTabView(store: store)
                .scrollIndicators(.never)
        )
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 464)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 464),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        func collectScrollViews(in root: NSView) -> [NSScrollView] {
            var found: [NSScrollView] = []
            var stack: [NSView] = [root]
            while let view = stack.popLast() {
                if let scrollView = view as? NSScrollView {
                    found.append(scrollView)
                }
                stack.append(contentsOf: view.subviews)
            }
            return found
        }

        let overviewScrollViews = collectScrollViews(in: host)
        XCTAssertGreaterThanOrEqual(overviewScrollViews.count, 2)
        for scrollView in overviewScrollViews {
            XCTAssertEqual(scrollView.scrollerStyle, .overlay)
            XCTAssertFalse(scrollView.hasVerticalScroller)
            XCTAssertFalse(scrollView.hasHorizontalScroller)
            XCTAssertEqual(scrollView.contentView.frame.width, scrollView.frame.width, accuracy: 0.5)
        }

        let mutated = overviewScrollViews[0]
        mutated.scrollerStyle = .legacy
        mutated.hasVerticalScroller = true
        mutated.tile()
        NotificationCenter.default.post(
            name: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil
        )
        try? await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        XCTAssertEqual(mutated.scrollerStyle, .overlay)
        XCTAssertFalse(mutated.hasVerticalScroller)
        XCTAssertEqual(mutated.contentView.frame.width, mutated.frame.width, accuracy: 0.5)

        store.isShowingPowerDetail = true
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        let detailScrollViews = collectScrollViews(in: host)
        XCTAssertGreaterThanOrEqual(detailScrollViews.count, 2)
        for scrollView in detailScrollViews {
            XCTAssertEqual(scrollView.scrollerStyle, .overlay)
            XCTAssertFalse(scrollView.hasVerticalScroller)
            XCTAssertFalse(scrollView.hasHorizontalScroller)
            XCTAssertEqual(scrollView.contentView.frame.width, scrollView.frame.width, accuracy: 0.5)
        }

        store.isShowingPowerDetail = false
        window.orderOut(nil)
        store.stop()
    }

    @MainActor
    func testMemoryRemainingMetricsFormattingAndCompactChartStyles() throws {
        let zeroMemory = MemorySnapshot.empty
        XCTAssertEqual(zeroMemory.remainingBytes, 0)
        XCTAssertEqual(zeroMemory.remainingFraction, 0)
        XCTAssertEqual(
            SystemTelemetryFormatter.compactMemoryBytes(0, totalBytes: 0),
            "--"
        )

        let total16GB: UInt64 = 16 * 1_073_741_824
        let used10GB: UInt64 = 10 * 1_073_741_824
        let memory = MemorySnapshot(
            usedBytes: used10GB,
            totalBytes: total16GB,
            activeBytes: 6 * 1_073_741_824,
            inactiveBytes: 2 * 1_073_741_824,
            wiredBytes: 2 * 1_073_741_824,
            compressedBytes: 2 * 1_073_741_824,
            freeBytes: 2 * 1_073_741_824,
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            pressure: .normal
        )
        XCTAssertEqual(memory.remainingBytes, 6 * 1_073_741_824)
        XCTAssertEqual(memory.remainingFraction, 6.0 / 16.0, accuracy: 0.000_1)
        XCTAssertEqual(
            SystemTelemetryFormatter.compactMemoryBytes(memory.remainingBytes, totalBytes: memory.totalBytes),
            "6.0G"
        )
        XCTAssertEqual(
            SystemTelemetryFormatter.compactMemoryBytes(512 * 1_048_576, totalBytes: total16GB),
            "512M"
        )
        XCTAssertEqual(
            SystemTelemetryFormatter.compactMemoryBytes(128 * 1_073_741_824, totalBytes: 256 * 1_073_741_824),
            "128G"
        )

        let suiteName = "SystemMonitorTests.Compact.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SystemMonitorStore(sampler: RichPowerMockSampler(), defaults: defaults)
        XCTAssertEqual(store.compactMetricMode, .memoryRemaining)
        XCTAssertEqual(store.compactMemoryChartStyle, .pie)

        for style in SystemCompactMemoryChartStyle.allCases {
            store.compactMemoryChartStyle = style
            for view in [
                AnyView(SystemCompactLeadingView(store: store)),
                AnyView(SystemCompactWidgetView(store: store)),
                AnyView(SystemCompactPeekView(store: store))
            ] {
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(x: 0, y: 0, width: 220, height: 62)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.width, 220)
            }
        }

        let reloaded = SystemMonitorStore(sampler: RichPowerMockSampler(), defaults: defaults)
        XCTAssertEqual(reloaded.compactMemoryChartStyle, .cylinder)
        store.stop()
        reloaded.stop()
    }

    @MainActor
    func testSystemMonitorStoreDefersFullSamplePastTransitionSettleWhileKeepingTimerActive() async throws {
        let suiteName = "SystemMonitorTests.TabSettle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let sampler = CountingSystemTelemetrySampler()
        let store = SystemMonitorStore(
            sampler: sampler,
            defaults: defaults,
            transitionSettleDelay: .milliseconds(80)
        )
        defer { store.stop() }

        store.setActive(isVisible: true, isSelectedTab: true)
        XCTAssertTrue(store.isTimerRunning)
        let immediateCount = await sampler.sampleAllCallCount
        XCTAssertEqual(immediateCount, 0, "Full telemetry sample should defer past the surface transition settle window")

        for _ in 0..<40 {
            if await sampler.sampleAllCallCount > 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let settledCount = await sampler.sampleAllCallCount
        XCTAssertEqual(settledCount, 1)
    }

    // MARK: - Helpers

    private func makePowerSnapshot(
        from parsed: MachPowerSampler.ParsedPowerMetrics,
        batteryTemp: Double? = nil
    ) -> PowerSnapshot {
        PowerSnapshot(
            systemWatts: parsed.systemWatts,
            averageWatts: parsed.systemWatts,
            recentWattsHistory: parsed.systemWatts.map { [$0] } ?? [],
            batteryPercent: parsed.batteryPercent,
            isCharging: parsed.isCharging,
            isPluggedIn: parsed.isPluggedIn,
            cycleCount: parsed.cycleCount,
            healthPercent: parsed.healthPercent,
            batteryInstalled: parsed.batteryInstalled,
            systemPowerInWatts: parsed.systemPowerInWatts,
            systemLoadWatts: parsed.systemLoadWatts,
            batteryPowerWatts: parsed.batteryPowerWatts,
            batteryVoltageVolts: parsed.batteryVoltageVolts,
            batteryAmps: parsed.batteryAmps,
            batteryTemperatureCelsius: batteryTemp ?? parsed.batteryTemperatureCelsius,
            designCapacityMAh: parsed.designCapacityMAh,
            fullChargeCapacityMAh: parsed.fullChargeCapacityMAh,
            nominalChargeCapacityMAh: parsed.nominalChargeCapacityMAh,
            remainingCapacityMAh: parsed.remainingCapacityMAh,
            designCycleCount: parsed.designCycleCount,
            batteryCondition: parsed.batteryCondition,
            batterySerial: parsed.batterySerial,
            timeToFullMinutes: parsed.timeToFullMinutes,
            timeToEmptyMinutes: parsed.timeToEmptyMinutes,
            isLowPowerMode: parsed.isLowPowerMode,
            adapterRatedWatts: parsed.adapterRatedWatts,
            adapterVoltageVolts: parsed.adapterVoltageVolts,
            adapterCurrentAmps: parsed.adapterCurrentAmps,
            adapterInputWatts: parsed.adapterInputWatts
        )
    }

    private func makeApp(id: String, name: String, cpu: Double, memMB: UInt64) -> AggregatedAppUsage {
        AggregatedAppUsage(
            id: id,
            bundleID: id,
            displayName: name,
            cpuPercent: cpu,
            memoryBytes: memMB * 1024 * 1024,
            pids: [100],
            processCount: 1,
            isZombieHost: false
        )
    }
}

private struct MockProcessTerminator: ProcessTerminating {
    let owners: [pid_t: uid_t]
    let runningApps: Set<pid_t>

    func ownerUID(for pid: pid_t) -> uid_t? {
        owners[pid]
    }

    func terminateRunningApp(pid: pid_t, force: Bool) -> Bool {
        runningApps.contains(pid)
    }

    func sendSignal(_ signal: Int32, to pid: pid_t) -> Int32 {
        0
    }
}

private struct MockThermalHardware: ThermalHardwareProbing {
    let gpu: Double?
    let celsius: Double?
    let delayNs: UInt64
    var batteryCelsius: Double? = nil

    func readRawGPUUsagePercent() -> Double? {
        gpu
    }

    func readRawSoCCelsius() -> Double? {
        if delayNs > 0 {
            Thread.sleep(forTimeInterval: TimeInterval(delayNs) / 1_000_000_000.0)
        }
        return celsius
    }

    func readRawBatteryCelsius() -> Double? {
        batteryCelsius
    }
}

private actor RichPowerMockSampler: SystemTelemetrySampling {
    func sampleAll(sortMode: ProcessSortMode, enableThermalProbe: Bool) async -> SystemMonitorSnapshot {
        SystemMonitorSnapshot(
            timestamp: Date(),
            cpu: CPUClusterSnapshot(
                totalPercent: 28,
                userPercent: 20,
                systemPercent: 8,
                idlePercent: 72,
                performanceCores: [34],
                efficiencyCores: [18],
                perCoreUsages: []
            ),
            memory: MemorySnapshot(
                usedBytes: 18_000_000_000,
                totalBytes: 34_359_738_368,
                activeBytes: 11_000_000_000,
                inactiveBytes: 5_000_000_000,
                wiredBytes: 3_500_000_000,
                compressedBytes: 3_500_000_000,
                freeBytes: 16_359_738_368,
                swapUsedBytes: 0,
                swapTotalBytes: 0,
                pressure: .normal
            ),
            network: .empty,
            power: PowerSnapshot(
                systemWatts: 11.52,
                averageWatts: 12.4,
                recentWattsHistory: [10.8, 11.2, 12.1, 11.52],
                batteryPercent: 82,
                isCharging: true,
                isPluggedIn: true,
                cycleCount: 105,
                healthPercent: 89,
                batteryInstalled: true,
                systemPowerInWatts: 42.15,
                systemLoadWatts: 11.52,
                batteryPowerWatts: 30.63,
                batteryVoltageVolts: 12.62,
                batteryAmps: 2.43,
                batteryTemperatureCelsius: 31.9,
                designCapacityMAh: 6075,
                fullChargeCapacityMAh: 5252,
                nominalChargeCapacityMAh: 5402,
                remainingCapacityMAh: 4412,
                designCycleCount: 1000,
                batteryCondition: "Normal",
                batterySerial: "F8Y3227H0XQQ1LTAP",
                timeToFullMinutes: 53,
                timeToEmptyMinutes: nil,
                isLowPowerMode: false,
                adapterRatedWatts: 45,
                adapterVoltageVolts: 19.17,
                adapterCurrentAmps: 2.20,
                adapterInputWatts: 42.15
            ),
            peripherals: [
                PeripheralBatterySnapshot(
                    id: "kb-1",
                    name: "Magic Keyboard",
                    kind: .keyboard,
                    percent: 78,
                    subLevels: nil
                )
            ],
            processes: ProcessListSnapshot(
                apps: [
                    AggregatedAppUsage(
                        id: "com.apple.dt.Xcode",
                        bundleID: "com.apple.dt.Xcode",
                        displayName: "Xcode",
                        cpuPercent: 42.5,
                        memoryBytes: 2_100_000_000,
                        pids: [201],
                        processCount: 2,
                        isZombieHost: false
                    ),
                    AggregatedAppUsage(
                        id: "com.apple.FinalCut",
                        bundleID: "com.apple.FinalCut",
                        displayName: "Final Cut Pro",
                        cpuPercent: 18.5,
                        memoryBytes: 1_200_000_000,
                        pids: [202],
                        processCount: 1,
                        isZombieHost: false
                    ),
                    AggregatedAppUsage(
                        id: "com.google.Chrome",
                        bundleID: "com.google.Chrome",
                        displayName: "Google Chrome",
                        cpuPercent: 8.2,
                        memoryBytes: 1_500_000_000,
                        pids: [203],
                        processCount: 3,
                        isZombieHost: false
                    )
                ],
                zombieCount: 0,
                totalProcessCount: 6
            ),
            thermal: ThermalSnapshot(socCelsius: 48.5, gpuUsagePercent: 19.0, batteryCelsius: 31.9)
        )
    }

    func quit(app: AggregatedAppUsage, force: Bool) async -> Result<Int, ProcessTerminationError> {
        .success(1)
    }
}

private actor CountingSystemTelemetrySampler: SystemTelemetrySampling {
    private(set) var sampleAllCallCount = 0

    func sampleAll(sortMode: ProcessSortMode, enableThermalProbe: Bool) async -> SystemMonitorSnapshot {
        sampleAllCallCount += 1
        return SystemMonitorSnapshot(
            timestamp: Date(),
            cpu: .empty,
            memory: .empty,
            network: .empty,
            power: .empty,
            peripherals: [],
            processes: .empty,
            thermal: .unavailable
        )
    }

    func quit(app: AggregatedAppUsage, force: Bool) async -> Result<Int, ProcessTerminationError> {
        .success(1)
    }
}

private actor MockSystemTelemetrySampler: SystemTelemetrySampling {
    func sampleAll(sortMode: ProcessSortMode, enableThermalProbe: Bool) async -> SystemMonitorSnapshot {
        SystemMonitorSnapshot(
            timestamp: Date(),
            cpu: .empty,
            memory: .empty,
            network: .empty,
            power: .empty,
            peripherals: [],
            processes: .empty,
            thermal: .unavailable
        )
    }

    func quit(app: AggregatedAppUsage, force: Bool) async -> Result<Int, ProcessTerminationError> {
        .success(1)
    }
}
