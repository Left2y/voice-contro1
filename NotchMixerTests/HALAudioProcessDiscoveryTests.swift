import CoreAudio
import Foundation
import XCTest
@testable import NotchMixer

final class HALAudioProcessDiscoveryTests: XCTestCase {
    func testProcessDiscoveryReadsHALWithoutDuplicateObjectIDs() throws {
        let processes = try HALAudioProcessDiscovery().discoverProcesses()
        let objectIDs = processes.map(\.objectID)

        XCTAssertEqual(Set(objectIDs).count, objectIDs.count)
        XCTAssertTrue(processes.allSatisfy { $0.processID > 0 })
        XCTAssertFalse(processes.contains(where: { $0.processID == getpid() }))
    }

    func testResolverPromotesBrowserAudioHelperToParentApplication() {
        let resolver = AudioProcessApplicationResolver(
            applicationLookup: { processID in
                processID == 100
                    ? AudioProcessApplicationIdentity(
                        bundleID: "company.thebrowser.dia",
                        displayName: "Dia"
                    )
                    : nil
            },
            parentProcessLookup: { processID in
                processID == 101 ? 100 : nil
            },
            registeredApplicationLookup: { _ in nil }
        )

        let application = resolver.resolve(
            processID: 101,
            audioBundleID: "company.thebrowser.browser.helper"
        )

        XCTAssertEqual(
            application,
            AudioProcessApplicationIdentity(
                bundleID: "company.thebrowser.dia",
                displayName: "Dia"
            )
        )
    }

    func testResolverUsesRegisteredHostNameWhenAudioBundleIDIsAlreadyCorrect() {
        let resolver = AudioProcessApplicationResolver(
            applicationLookup: { processID in
                processID == 201
                    ? AudioProcessApplicationIdentity(
                        bundleID: "com.apple.WebKit.WebContent",
                        displayName: "helper"
                    )
                    : nil
            },
            parentProcessLookup: { _ in 1 },
            registeredApplicationLookup: { bundleID in
                bundleID == "com.apple.Safari"
                    ? AudioProcessApplicationIdentity(bundleID: bundleID, displayName: "Safari")
                    : nil
            }
        )

        let application = resolver.resolve(
            processID: 201,
            audioBundleID: "com.apple.Safari"
        )

        XCTAssertEqual(
            application,
            AudioProcessApplicationIdentity(bundleID: "com.apple.Safari", displayName: "Safari")
        )
    }

    func testResolverLeavesUnrelatedAudioApplicationUnchanged() {
        let resolver = AudioProcessApplicationResolver(
            applicationLookup: { processID in
                processID == 301
                    ? AudioProcessApplicationIdentity(
                        bundleID: "com.tencent.QQMusicMac",
                        displayName: "QQ音乐"
                    )
                    : nil
            },
            parentProcessLookup: { _ in
                XCTFail("A normal application should not require a parent-process lookup")
                return nil
            },
            registeredApplicationLookup: { _ in nil }
        )

        let application = resolver.resolve(
            processID: 301,
            audioBundleID: "com.tencent.QQMusicMac"
        )

        XCTAssertEqual(
            application,
            AudioProcessApplicationIdentity(
                bundleID: "com.tencent.QQMusicMac",
                displayName: "QQ音乐"
            )
        )
    }

    func testResolverPromotesLaunchdOwnedWebKitHelperUsingDecoratedName() {
        let resolver = AudioProcessApplicationResolver(
            applicationLookup: { processID in
                processID == 401
                    ? AudioProcessApplicationIdentity(
                        bundleID: "com.apple.WebKit.GPU",
                        displayName: "QQ音乐 Graphics and Media"
                    )
                    : nil
            },
            parentProcessLookup: { _ in 1 },
            registeredApplicationLookup: { _ in nil },
            decoratedHostLookup: { name in
                name == "QQ音乐"
                    ? AudioProcessApplicationIdentity(
                        bundleID: "com.tencent.QQMusicMac",
                        displayName: name
                    )
                    : nil
            }
        )

        let application = resolver.resolve(
            processID: 401,
            audioBundleID: "com.apple.WebKit.GPU"
        )

        XCTAssertEqual(
            application,
            AudioProcessApplicationIdentity(
                bundleID: "com.tencent.QQMusicMac",
                displayName: "QQ音乐"
            )
        )
    }

    func testProcessMonitorObservesIsRunningAndIsRunningOutputSelectors() {
        let selectors = HALAudioProcessMonitor.processStateAddresses.map(\.mSelector)
        XCTAssertTrue(selectors.contains(kAudioProcessPropertyIsRunning))
        XCTAssertTrue(selectors.contains(kAudioProcessPropertyIsRunningOutput))
    }

    func testProcessMonitorStateDiffDetectsRunningOutputTransitionsWithoutFalsePositives() {
        let baseline: [AudioObjectID: Bool] = [101: false, 102: true]
        XCTAssertFalse(
            HALAudioProcessMonitor.hasRunningOutputStateChanged(
                previous: baseline,
                current: [101: false, 102: true]
            )
        )
        XCTAssertTrue(
            HALAudioProcessMonitor.hasRunningOutputStateChanged(
                previous: baseline,
                current: [101: true, 102: true]
            )
        )
        XCTAssertTrue(
            HALAudioProcessMonitor.hasRunningOutputStateChanged(
                previous: baseline,
                current: [101: false, 102: false]
            )
        )
        XCTAssertTrue(
            HALAudioProcessMonitor.hasRunningOutputStateChanged(
                previous: baseline,
                current: [101: false, 102: true, 103: false]
            )
        )
    }

    func testProcessMonitorReceivesCallbacksWhenChildProcessStartsAndStopsSilentAudio() throws {
        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0

            func increment() {
                lock.withLock { count += 1 }
            }

            func reset() {
                lock.withLock { count = 0 }
            }

            var value: Int {
                lock.withLock { count }
            }
        }

        let counter = CounterBox()
        // Use a long reconciliation interval so this test specifically proves
        // Core Audio's real-time kAudioProcessPropertyIsRunning listener fires.
        let monitor = HALAudioProcessMonitor(reconciliationInterval: 60)
        try monitor.start {
            counter.increment()
        }
        defer { monitor.stop() }

        let childScript = """
        import AVFoundation
        import Foundation
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0.0
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        buffer.frameLength = 48000
        try engine.start()
        engine.stop()
        print("IDLE")
        fflush(stdout)
        _ = readLine()
        try engine.start()
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
        print("PLAYING")
        fflush(stdout)
        _ = readLine()
        player.stop()
        engine.stop()
        print("STOPPED")
        fflush(stdout)
        _ = readLine()
        """

        let stdoutPipe = Pipe()
        let stdinPipe = Pipe()
        let child = Process()
        child.executableURL = URL(filePath: "/usr/bin/swift")
        child.arguments = ["-e", childScript]
        child.standardOutput = stdoutPipe
        child.standardInput = stdinPipe
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? stdinPipe.fileHandleForWriting.close()
            if child.isRunning {
                child.terminate()
                child.waitUntilExit()
            }
        }

        func waitForChildLine(_ expected: String, timeout: TimeInterval = 10) {
            let deadline = Date().addingTimeInterval(timeout)
            var collected = ""
            while Date() < deadline {
                let chunk = stdoutPipe.fileHandleForReading.availableData
                if !chunk.isEmpty,
                   let text = String(data: chunk, encoding: .utf8) {
                    collected += text
                    if collected.contains(expected) {
                        return
                    }
                }
                if !child.isRunning {
                    break
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            XCTFail("Timed out waiting for child stage '\(expected)'; got: \(collected)")
        }

        func waitUntil(timeout: TimeInterval = 3.0, _ predicate: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if predicate() {
                    return true
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            return predicate()
        }

        waitForChildLine("IDLE")
        let discovery = HALAudioProcessDiscovery()
        XCTAssertTrue(
            waitUntil {
                (try? discovery.discoverProcesses().contains(where: { $0.processID == child.processIdentifier && !$0.isRunningOutput })) == true
            },
            "Persistent idle child process should be registered with isRunningOutput == false"
        )

        // Ensure process list change notifications have settled, then assert a
        // playback transition triggers a real-time callback without respawn.
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        counter.reset()

        try stdinPipe.fileHandleForWriting.write(contentsOf: Data("play\n".utf8))
        waitForChildLine("PLAYING")

        XCTAssertTrue(
            waitUntil {
                counter.value > 0
                    && (try? discovery.discoverProcesses().first(where: { $0.processID == child.processIdentifier })?.isRunningOutput) == true
            },
            "Starting silent playback on an existing process must trigger HALAudioProcessMonitor and report isRunningOutput == true"
        )

        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        counter.reset()

        try stdinPipe.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
        waitForChildLine("STOPPED")

        XCTAssertTrue(
            waitUntil {
                counter.value > 0
                    && (try? discovery.discoverProcesses().first(where: { $0.processID == child.processIdentifier })?.isRunningOutput) == false
            },
            "Stopping playback on an existing process must trigger HALAudioProcessMonitor and report isRunningOutput == false"
        )

        try stdinPipe.fileHandleForWriting.write(contentsOf: Data("exit\n".utf8))
        child.waitUntilExit()
    }
}
