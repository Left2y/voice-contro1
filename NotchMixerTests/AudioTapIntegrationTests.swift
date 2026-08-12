import AVFAudio
import XCTest
@testable import NotchMixer

final class AudioTapIntegrationTests: XCTestCase {
    func testProcessTapAppliesQuarterGainAndStopsSafely() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["NOTCHMIXER_RUN_AUDIO_INTEGRATION"] == "1",
            "Set NOTCHMIXER_RUN_AUDIO_INTEGRATION=1 to run the permission-gated hardware test."
        )

        let toneURL = FileManager.default.temporaryDirectory
            .appending(path: "NotchMixer-Integration-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: toneURL) }
        try writeTone(to: toneURL, duration: 60)

        let player = Process()
        player.executableURL = URL(filePath: "/usr/bin/afplay")
        player.arguments = [toneURL.path]
        try player.run()
        defer {
            if player.isRunning { player.terminate() }
        }

        let processObjectID = try waitForAudioProcessObjectID(pid: player.processIdentifier)
        let engine = NMAudioChannelEngine()
        defer { engine.stopImmediately() }

        try engine.start(
            channelID: "integration.afplay",
            processObjectIDs: [NSNumber(value: processObjectID)],
            volume: 0.25,
            muted: false
        )
        XCTAssertTrue(engine.isRunning)

        let metrics = try waitForAudioCallbacks(engine: engine)
        XCTAssertGreaterThan(metrics.callbackCount, 0)
        XCTAssertGreaterThan(metrics.inputPeak, 0.1)
        XCTAssertGreaterThan(metrics.outputPeak, 0.02)
        XCTAssertEqual(metrics.outputPeak / metrics.inputPeak, 0.25, accuracy: 0.04)
        XCTAssertEqual(metrics.invalidSampleCount, 0)

        engine.isMuted = true
        let mutedMetrics = try waitForAudioMetrics(engine: engine) { candidate in
            candidate.callbackCount > metrics.callbackCount + 4
                && candidate.inputPeak > 0.1
                && candidate.outputPeak < 0.001
        }
        XCTAssertGreaterThan(mutedMetrics.inputPeak, 0.1)
        XCTAssertLessThan(mutedMetrics.outputPeak, 0.001)

        engine.stopGracefully()
        XCTAssertFalse(engine.isRunning)
        XCTAssertTrue(player.isRunning, "The native source must keep running after the tap is destroyed.")
    }

    func testTwoProcessTapsRemainIndependent() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["NOTCHMIXER_RUN_AUDIO_INTEGRATION"] == "1",
            "Set NOTCHMIXER_RUN_AUDIO_INTEGRATION=1 to run the permission-gated hardware test."
        )

        let toneURL = FileManager.default.temporaryDirectory
            .appending(path: "NotchMixer-Concurrency-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: toneURL) }
        try writeTone(to: toneURL, duration: 60)

        let firstPlayer = try startPlayer(url: toneURL)
        let secondPlayer = try startPlayer(url: toneURL)
        defer {
            if firstPlayer.isRunning { firstPlayer.terminate() }
            if secondPlayer.isRunning { secondPlayer.terminate() }
        }

        let firstProcessID = try waitForAudioProcessObjectID(pid: firstPlayer.processIdentifier)
        let secondProcessID = try waitForAudioProcessObjectID(pid: secondPlayer.processIdentifier)
        let graph = NMAudioGraphEngine()
        defer { graph.stopImmediately() }

        try graph.addChannel(
            channelID: "integration.first",
            processObjectIDs: [NSNumber(value: firstProcessID)],
            volume: 0.25,
            muted: false
        )
        try graph.addChannel(
            channelID: "integration.second",
            processObjectIDs: [NSNumber(value: secondProcessID)],
            volume: 0.5,
            muted: false
        )

        let firstMetrics = try waitForAudioCallbacks(
            graph: graph,
            channelID: "integration.first"
        )
        let secondMetrics = try waitForAudioCallbacks(
            graph: graph,
            channelID: "integration.second"
        )
        XCTAssertEqual(firstMetrics.outputPeak / firstMetrics.inputPeak, 0.25, accuracy: 0.04)
        XCTAssertEqual(secondMetrics.outputPeak / secondMetrics.inputPeak, 0.5, accuracy: 0.04)

        graph.setControl(volume: 0.25, muted: true, channelID: "integration.first")
        _ = try waitForAudioMetrics(graph: graph, channelID: "integration.first") { candidate in
            candidate.callbackCount > firstMetrics.callbackCount + 4
                && candidate.inputPeak > 0.1
                && candidate.outputPeak < 0.001
        }
        let secondAfterMute = try waitForAudioMetrics(
            graph: graph,
            channelID: "integration.second"
        ) { candidate in
            candidate.callbackCount > secondMetrics.callbackCount + 4
                && candidate.inputPeak > 0.1
        }
        XCTAssertEqual(secondAfterMute.outputPeak / secondAfterMute.inputPeak, 0.5, accuracy: 0.04)

        graph.removeChannel(channelID: "integration.first", gracefully: true)
        XCTAssertTrue(firstPlayer.isRunning)
        XCTAssertTrue(graph.isRunning)
        XCTAssertTrue(secondPlayer.isRunning)
        graph.removeChannel(channelID: "integration.second", gracefully: true)
        XCTAssertFalse(graph.isRunning)
        XCTAssertTrue(secondPlayer.isRunning)
    }

    func testDistinctSourceAmplitudesStayBoundToTheirOwnRoutes() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["NOTCHMIXER_RUN_AUDIO_INTEGRATION"] == "1",
            "Set NOTCHMIXER_RUN_AUDIO_INTEGRATION=1 to run the permission-gated hardware test."
        )

        let quietToneURL = FileManager.default.temporaryDirectory
            .appending(path: "NotchMixer-Quiet-\(UUID().uuidString).caf")
        let loudToneURL = FileManager.default.temporaryDirectory
            .appending(path: "NotchMixer-Loud-\(UUID().uuidString).caf")
        defer {
            try? FileManager.default.removeItem(at: quietToneURL)
            try? FileManager.default.removeItem(at: loudToneURL)
        }
        try writeTone(
            to: quietToneURL,
            duration: 30,
            frequency: 697,
            amplitude: 0.18
        )
        try writeTone(
            to: loudToneURL,
            duration: 30,
            frequency: 1_337,
            amplitude: 0.72
        )

        let quietPlayer = try startPlayer(url: quietToneURL)
        let loudPlayer = try startPlayer(url: loudToneURL)
        defer {
            if quietPlayer.isRunning { quietPlayer.terminate() }
            if loudPlayer.isRunning { loudPlayer.terminate() }
        }

        let quietProcessID = try waitForAudioProcessObjectID(
            pid: quietPlayer.processIdentifier
        )
        let loudProcessID = try waitForAudioProcessObjectID(
            pid: loudPlayer.processIdentifier
        )
        let graph = NMAudioGraphEngine()
        defer { graph.stopImmediately() }

        try graph.addChannel(
            channelID: "integration.quiet",
            processObjectIDs: [NSNumber(value: quietProcessID)],
            volume: 1,
            muted: false
        )
        try graph.addChannel(
            channelID: "integration.loud",
            processObjectIDs: [NSNumber(value: loudProcessID)],
            volume: 1,
            muted: false
        )

        let quietMetrics = try waitForAudioCallbacks(
            graph: graph,
            channelID: "integration.quiet"
        )
        let loudMetrics = try waitForAudioCallbacks(
            graph: graph,
            channelID: "integration.loud"
        )
        XCTAssertGreaterThan(
            loudMetrics.inputPeak,
            quietMetrics.inputPeak * 3,
            "Each waveform meter must remain attached to its source route."
        )
        XCTAssertEqual(quietMetrics.invalidSampleCount, 0)
        XCTAssertEqual(loudMetrics.invalidSampleCount, 0)

        graph.removeChannel(
            channelID: "integration.quiet",
            gracefully: true
        )
        let loudAfterRemoval = try waitForAudioMetrics(
            graph: graph,
            channelID: "integration.loud"
        ) { candidate in
            candidate.callbackCount > loudMetrics.callbackCount + 4
                && candidate.inputPeak > 0.5
        }
        XCTAssertGreaterThan(loudAfterRemoval.inputPeak, 0.5)
        XCTAssertEqual(loudAfterRemoval.invalidSampleCount, 0)
        XCTAssertTrue(loudPlayer.isRunning)
    }

    func testSixtySecondSoakMaintainsHeartbeatAndValidSamples() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["NOTCHMIXER_RUN_AUDIO_INTEGRATION"] == "1",
            "Set NOTCHMIXER_RUN_AUDIO_INTEGRATION=1 to run the permission-gated hardware test."
        )

        let toneURL = FileManager.default.temporaryDirectory
            .appending(path: "NotchMixer-Soak-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: toneURL) }
        try writeTone(to: toneURL, duration: 90)

        let player = try startPlayer(url: toneURL)
        defer {
            if player.isRunning { player.terminate() }
        }
        let processObjectID = try waitForAudioProcessObjectID(pid: player.processIdentifier)
        let engine = NMAudioChannelEngine()
        defer { engine.stopImmediately() }
        try engine.start(
            channelID: "integration.soak",
            processObjectIDs: [NSNumber(value: processObjectID)],
            volume: 0.8,
            muted: false
        )

        var metrics = try waitForAudioCallbacks(engine: engine)
        let initialCallbackCount = metrics.callbackCount
        var previousCallbackCount = metrics.callbackCount
        var stalledPolls = 0
        var gainStep = 0
        let deadline = Date().addingTimeInterval(60)

        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            metrics = engine.metrics()
            if metrics.callbackCount == previousCallbackCount {
                stalledPolls += 1
            } else {
                stalledPolls = 0
                previousCallbackCount = metrics.callbackCount
            }
            XCTAssertLessThan(stalledPolls, 8, "The real-time callback stopped for two seconds.")
            XCTAssertEqual(metrics.invalidSampleCount, 0)

            let elapsed = 60 - deadline.timeIntervalSinceNow
            let currentGainStep = Int(elapsed / 5)
            if currentGainStep != gainStep {
                gainStep = currentGainStep
                engine.volume = gainStep.isMultiple(of: 2) ? 0.8 : 0.2
            }
        }

        XCTAssertGreaterThan(metrics.callbackCount - initialCallbackCount, 1_000)
        XCTAssertGreaterThan(metrics.inputPeak, 0.1)
        engine.stopGracefully()
        XCTAssertFalse(engine.isRunning)
        XCTAssertTrue(player.isRunning)
    }

    private func waitForAudioProcessObjectID(pid: Int32) throws -> UInt32 {
        let deadline = Date().addingTimeInterval(4)
        repeat {
            if let snapshot = try HALAudioProcessDiscovery()
                .discoverProcesses()
                .first(where: { $0.processID == pid }) {
                return snapshot.objectID
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        throw IntegrationError.timedOutWaitingForProcess
    }

    private func waitForAudioCallbacks(engine: NMAudioChannelEngine) throws -> NMAudioChannelMetrics {
        try waitForAudioMetrics(engine: engine) { metrics in
            metrics.callbackCount > 4 && metrics.inputPeak > 0.1
        }
    }

    private func waitForAudioMetrics(
        engine: NMAudioChannelEngine,
        predicate: (NMAudioChannelMetrics) -> Bool
    ) throws -> NMAudioChannelMetrics {
        let deadline = Date().addingTimeInterval(5)
        var lastMetrics = engine.metrics()
        repeat {
            let metrics = engine.metrics()
            lastMetrics = metrics
            if predicate(metrics) {
                return metrics
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        throw IntegrationError.timedOutWaitingForCallbacks(
            callbackCount: lastMetrics.callbackCount,
            inputPeak: lastMetrics.inputPeak,
            outputPeak: lastMetrics.outputPeak
        )
    }

    private func waitForAudioCallbacks(
        graph: NMAudioGraphEngine,
        channelID: String
    ) throws -> NMAudioChannelMetrics {
        try waitForAudioMetrics(graph: graph, channelID: channelID) { metrics in
            metrics.callbackCount > 4 && metrics.inputPeak > 0.1
        }
    }

    private func waitForAudioMetrics(
        graph: NMAudioGraphEngine,
        channelID: String,
        predicate: (NMAudioChannelMetrics) -> Bool
    ) throws -> NMAudioChannelMetrics {
        let deadline = Date().addingTimeInterval(8)
        var lastMetrics = graph.metrics(channelID: channelID)
        repeat {
            let metrics = graph.metrics(channelID: channelID)
            lastMetrics = metrics
            if predicate(metrics) {
                return metrics
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        throw IntegrationError.timedOutWaitingForCallbacks(
            callbackCount: lastMetrics.callbackCount,
            inputPeak: lastMetrics.inputPeak,
            outputPeak: lastMetrics.outputPeak
        )
    }

    private func startPlayer(url: URL) throws -> Process {
        let player = Process()
        player.executableURL = URL(filePath: "/usr/bin/afplay")
        player.arguments = [url.path]
        try player.run()
        return player
    }

    private func writeTone(
        to url: URL,
        duration: Double,
        frequency: Double = 440,
        amplitude: Double = 0.5
    ) throws {
        let sampleRate = 48_000.0
        let channelCount: AVAudioChannelCount = 2
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channelCount,
            interleaved: false
        ))
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let framesPerChunk: AVAudioFrameCount = 4_800
        let totalFrames = Int(sampleRate * duration)
        var writtenFrames = 0
        let phaseStep = 2 * Double.pi * frequency / sampleRate
        let phaseStepSine = sin(phaseStep)
        let phaseStepCosine = cos(phaseStep)
        var oscillatorSine = 0.0
        var oscillatorCosine = 1.0

        while writtenFrames < totalFrames {
            let frameCount = min(Int(framesPerChunk), totalFrames - writtenFrames)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frameCount)
            ))
            buffer.frameLength = AVAudioFrameCount(frameCount)
            let channelData = try XCTUnwrap(buffer.floatChannelData)
            for frame in 0..<frameCount {
                let sample = Float(oscillatorSine * amplitude)
                for channel in 0..<Int(channelCount) {
                    channelData[channel][frame] = sample
                }
                let nextSine = oscillatorSine * phaseStepCosine
                    + oscillatorCosine * phaseStepSine
                oscillatorCosine = oscillatorCosine * phaseStepCosine
                    - oscillatorSine * phaseStepSine
                oscillatorSine = nextSine
            }
            try file.write(from: buffer)
            writtenFrames += frameCount
        }
    }
}

private enum IntegrationError: Error {
    case timedOutWaitingForProcess
    case timedOutWaitingForCallbacks(callbackCount: UInt64, inputPeak: Float, outputPeak: Float)
}
