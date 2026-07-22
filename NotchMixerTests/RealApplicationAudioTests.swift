import XCTest
@testable import NotchMixer

@MainActor
final class RealApplicationAudioTests: XCTestCase {
    func testSafariAndQQMusicRemainIndependent() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["NOTCHMIXER_RUN_REAL_APP_INTEGRATION"] == "1",
            "Use the NotchMixerRealAppIntegration scheme with Safari and QQ Music playing."
        )

        let discovery = HALAudioProcessDiscovery()
        let liveChannels = try await waitForLiveChannels(discovery: discovery)
        let safari = try XCTUnwrap(
            liveChannels.first(where: isSafari),
            "Safari must be playing the bundled Web Audio acceptance tone."
        )
        let qqMusic = try XCTUnwrap(
            liveChannels.first(where: isQQMusic),
            "QQ Music must be playing a track."
        )
        let settings = VolatileMixerSettingsStore()
        let model = AppModel(
            discovery: discovery,
            settingsStore: settings,
            startsMonitoring: false
        )
        defer { model.restoreAllNative() }

        model.setVolume(0.25, for: safari)
        model.setVolume(0.5, for: qqMusic)
        try await waitForActive([safari, qqMusic], in: model)

        let safariMetrics = try await waitForMetrics(channel: safari, in: model) { metrics in
            metrics.callbackCount > 4
                && metrics.inputPeak > 0.005
                && abs((metrics.outputPeak / metrics.inputPeak) - 0.25) < 0.05
        }
        let qqMetrics = try await waitForMetrics(channel: qqMusic, in: model) { metrics in
            metrics.callbackCount > 4
                && metrics.inputPeak > 0.005
                && abs((metrics.outputPeak / metrics.inputPeak) - 0.5) < 0.06
        }
        XCTAssertEqual(safariMetrics.invalidSampleCount, 0)
        XCTAssertEqual(qqMetrics.invalidSampleCount, 0)

        model.toggleMute(for: safari)
        _ = try await waitForMetrics(channel: safari, in: model) { metrics in
            metrics.callbackCount > safariMetrics.callbackCount + 4
                && metrics.inputPeak > 0.005
                && metrics.outputPeak < 0.001
        }
        let qqAfterSafariMute = try await waitForMetrics(channel: qqMusic, in: model) { metrics in
            metrics.callbackCount > qqMetrics.callbackCount + 4
                && metrics.inputPeak > 0.005
                && abs((metrics.outputPeak / metrics.inputPeak) - 0.5) < 0.06
        }
        XCTAssertEqual(qqAfterSafariMute.invalidSampleCount, 0)

        model.restoreNative(safari)
        model.restoreNative(qqMusic)
        try await Task.sleep(for: .milliseconds(500))

        let afterRestore = try discovery.discoverProcesses()
        XCTAssertTrue(afterRestore.contains(where: { $0.isRunningOutput && isSafariProcess($0) }))
        XCTAssertTrue(afterRestore.contains(where: { $0.isRunningOutput && isQQMusicProcess($0) }))
    }

    private func waitForLiveChannels(
        discovery: HALAudioProcessDiscovery
    ) async throws -> [AppChannelSnapshot] {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let channels = AppChannelProjector.project(try discovery.discoverProcesses())
                .filter(\.isRunningOutput)
            if channels.contains(where: isSafari), channels.contains(where: isQQMusic) {
                return channels
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw RealApplicationTestError.timedOutWaitingForSources
    }

    private func waitForActive(
        _ channels: [AppChannelSnapshot],
        in model: AppModel
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let health = channels.map { model.control(for: $0).health }
            if health.allSatisfy({ $0 == .active }) {
                return
            }
            if let failure = health.compactMap(failureMessage).first {
                throw RealApplicationTestError.channelFailed(failure)
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        throw RealApplicationTestError.timedOutWaitingForChannels
    }

    private func waitForMetrics(
        channel: AppChannelSnapshot,
        in model: AppModel,
        predicate: (AudioChannelMetricsSnapshot) -> Bool
    ) async throws -> AudioChannelMetricsSnapshot {
        let deadline = ContinuousClock.now + .seconds(6)
        var lastMetrics: AudioChannelMetricsSnapshot?
        repeat {
            if let metrics = await model.metricsSnapshot(for: channel) {
                lastMetrics = metrics
                if predicate(metrics) {
                    return metrics
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        throw RealApplicationTestError.timedOutWaitingForMetrics(lastMetrics)
    }

    private func isSafari(_ channel: AppChannelSnapshot) -> Bool {
        let identity = "\(channel.bundleID ?? "") \(channel.displayName)".lowercased()
        return identity.contains("safari")
    }

    private func isQQMusic(_ channel: AppChannelSnapshot) -> Bool {
        let identity = "\(channel.bundleID ?? "") \(channel.displayName)".lowercased()
        return identity.contains("qqmusic") || identity.contains("qq音乐")
    }

    private func isSafariProcess(_ process: AudioProcessSnapshot) -> Bool {
        let identity = "\(process.bundleID ?? "") \(process.displayName)".lowercased()
        return identity.contains("safari")
    }

    private func isQQMusicProcess(_ process: AudioProcessSnapshot) -> Bool {
        let identity = "\(process.bundleID ?? "") \(process.displayName)".lowercased()
        return identity.contains("qqmusic") || identity.contains("qq音乐")
    }

    private func failureMessage(_ health: MixerChannelHealth) -> String? {
        guard case let .failed(message) = health else { return nil }
        return message
    }
}

private final class VolatileMixerSettingsStore: MixerSettingsStoring {
    private var settings: [String: StoredMixerSetting] = [:]

    func load() -> [String: StoredMixerSetting] {
        settings
    }

    func save(_ settings: [String: StoredMixerSetting]) {
        self.settings = settings
    }
}

private enum RealApplicationTestError: Error {
    case timedOutWaitingForSources
    case timedOutWaitingForChannels
    case channelFailed(String)
    case timedOutWaitingForMetrics(AudioChannelMetricsSnapshot?)
}
