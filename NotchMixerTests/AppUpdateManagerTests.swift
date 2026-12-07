import CryptoKit
import Foundation
import os
import XCTest
@testable import NotchMixer

@MainActor
final class AppUpdateManagerTests: XCTestCase {
    func testSemanticVersionParsingAndComparison() throws {
        let v73 = try XCTUnwrap(AppSemanticVersion(parsing: "v0.7.3", buildNumber: 43))
        let v74 = try XCTUnwrap(AppSemanticVersion(parsing: "0.7.4", buildNumber: 44))
        let v74b45 = try XCTUnwrap(AppSemanticVersion(parsing: "v0.7.4", buildNumber: 45))
        let v74Beta1 = try XCTUnwrap(AppSemanticVersion(parsing: "0.7.4-beta.1"))
        let v74Beta2 = try XCTUnwrap(AppSemanticVersion(parsing: "0.7.4-beta.2"))
        let v74Beta10 = try XCTUnwrap(AppSemanticVersion(parsing: "0.7.4-beta.10"))

        XCTAssertLessThan(v73, v74)
        XCTAssertLessThan(v74, v74b45)
        XCTAssertLessThan(v74Beta1, v74Beta2)
        XCTAssertLessThan(v74Beta2, v74Beta10)
        XCTAssertLessThan(v74Beta10, v74)
        XCTAssertEqual(v74.shortString, "0.7.4")
        XCTAssertEqual(v74.displayString, "v0.7.4 (Build 44)")

        XCTAssertNil(AppSemanticVersion(parsing: ""))
        XCTAssertNil(AppSemanticVersion(parsing: "v"))
        XCTAssertNil(AppSemanticVersion(parsing: "1"))
        XCTAssertNil(AppSemanticVersion(parsing: "1.2.3.4"))
        XCTAssertNil(AppSemanticVersion(parsing: "0.7.4-"))
    }

    func testGitHubURLAllowlistRejectsUntrustedHostsAndSchemes() throws {
        XCTAssertTrue(GitHubUpdateSecurity.isTrustedGitHubURL(try XCTUnwrap(URL(string: "https://api.github.com/repos/Left2y/voice-contro1/releases/latest"))))
        XCTAssertTrue(GitHubUpdateSecurity.isTrustedGitHubURL(try XCTUnwrap(URL(string: "https://github.com/Left2y/voice-contro1/releases/tag/v0.7.4"))))
        XCTAssertTrue(GitHubUpdateSecurity.isTrustedGitHubURL(try XCTUnwrap(URL(string: "https://release-assets.githubusercontent.com/asset.zip"))))
        XCTAssertTrue(GitHubUpdateSecurity.isTrustedGitHubURL(try XCTUnwrap(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/123"))))

        XCTAssertFalse(GitHubUpdateSecurity.isTrustedGitHubURL(try XCTUnwrap(URL(string: "http://github.com/Left2y/voice-contro1"))))
        XCTAssertFalse(GitHubUpdateSecurity.isTrustedGitHubURL(try XCTUnwrap(URL(string: "https://evil.example.com/asset.zip"))))
        XCTAssertFalse(GitHubUpdateSecurity.isTrustedGitHubURL(try XCTUnwrap(URL(string: "https://github.com.evil.example/asset.zip"))))
        XCTAssertFalse(GitHubUpdateSecurity.isTrustedGitHubURL(try XCTUnwrap(URL(string: "https://user:pass@github.com/asset.zip"))))
    }

    func testGitHubReleaseParserSelectsZipOverDmgAndFiltersDraftOrPrerelease() throws {
        let singleJSON = """
        {
          "tag_name": "v0.7.5",
          "name": "Voice Contro1 v0.7.5 (Build 45)",
          "body": "Bug fixes and improvements",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-07T01:00:00Z",
          "html_url": "https://github.com/Left2y/voice-contro1/releases/tag/v0.7.5",
          "assets": [
            {
              "name": "Voice.Contro1-0.7.5-build45.dmg",
              "size": 7400000,
              "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "browser_download_url": "https://github.com/Left2y/voice-contro1/releases/download/v0.7.5/Voice.Contro1-0.7.5-build45.dmg"
            },
            {
              "name": "Voice.Contro1-0.7.5-build45.zip",
              "size": 7200000,
              "digest": "sha256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
              "browser_download_url": "https://github.com/Left2y/voice-contro1/releases/download/v0.7.5/Voice.Contro1-0.7.5-build45.zip"
            },
            {
              "name": "SHA256SUMS.txt",
              "size": 180,
              "browser_download_url": "https://github.com/Left2y/voice-contro1/releases/download/v0.7.5/SHA256SUMS.txt"
            },
            {
              "name": "Malicious.zip",
              "size": 100,
              "browser_download_url": "https://untrusted.example.com/Malicious.zip"
            }
          ]
        }
        """.data(using: .utf8)!

        let parsedSingle = try XCTUnwrap(
            GitHubReleaseParser.parseReleases(fromData: singleJSON, includePrereleases: false, isArrayEndpoint: false)
        )
        XCTAssertEqual(parsedSingle.tagName, "v0.7.5")
        XCTAssertEqual(parsedSingle.version.buildNumber, 45)
        XCTAssertEqual(parsedSingle.preferredAsset?.name, "Voice.Contro1-0.7.5-build45.zip")
        XCTAssertEqual(parsedSingle.preferredAsset?.kind, .zip)
        XCTAssertEqual(parsedSingle.preferredAsset?.sha256Digest, String(repeating: "b", count: 64))
        XCTAssertEqual(parsedSingle.dmgAsset?.name, "Voice.Contro1-0.7.5-build45.dmg")
        XCTAssertEqual(parsedSingle.checksumAssetURL?.lastPathComponent, "SHA256SUMS.txt")

        let arrayJSON = """
        [
          {
            "tag_name": "v0.9.0",
            "name": "Draft Release",
            "draft": true,
            "prerelease": false,
            "html_url": "https://github.com/Left2y/voice-contro1/releases/tag/v0.9.0",
            "assets": []
          },
          {
            "tag_name": "v0.8.0-beta.1",
            "name": "Voice Contro1 v0.8.0-beta.1 (Build 50)",
            "draft": false,
            "prerelease": true,
            "html_url": "https://github.com/Left2y/voice-contro1/releases/tag/v0.8.0-beta.1",
            "assets": [
              {
                "name": "Voice.Contro1-0.8.0-beta.1-build50.dmg",
                "size": 7500000,
                "browser_download_url": "https://github.com/Left2y/voice-contro1/releases/download/v0.8.0-beta.1/Voice.Contro1-0.8.0-beta.1-build50.dmg"
              }
            ]
          },
          {
            "tag_name": "v0.7.5",
            "name": "Voice Contro1 v0.7.5 (Build 45)",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/Left2y/voice-contro1/releases/tag/v0.7.5",
            "assets": [
              {
                "name": "Voice.Contro1-0.7.5-build45.dmg",
                "size": 7400000,
                "browser_download_url": "https://github.com/Left2y/voice-contro1/releases/download/v0.7.5/Voice.Contro1-0.7.5-build45.dmg"
              }
            ]
          }
        ]
        """.data(using: .utf8)!

        let stableOnly = try XCTUnwrap(
            GitHubReleaseParser.parseReleases(fromData: arrayJSON, includePrereleases: false, isArrayEndpoint: true)
        )
        XCTAssertEqual(stableOnly.tagName, "v0.7.5")
        XCTAssertEqual(stableOnly.preferredAsset?.kind, .dmg)

        let withPre = try XCTUnwrap(
            GitHubReleaseParser.parseReleases(fromData: arrayJSON, includePrereleases: true, isArrayEndpoint: true)
        )
        XCTAssertEqual(withPre.tagName, "v0.8.0-beta.1")
        XCTAssertTrue(withPre.isPrerelease)
        XCTAssertEqual(withPre.preferredAsset?.kind, .dmg)
    }

    func testChecksumParserAndCryptoKitSHA256Verification() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AppUpdateSHA-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data("Voice Contro1 update archive payload".utf8)
        let expectedHex = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let fileURL = tempDir.appendingPathComponent("Voice.Contro1-0.7.5-build45.zip")
        try payload.write(to: fileURL)

        let computed = try GitHubUpdateSecurity.sha256Hex(ofFileAt: fileURL)
        XCTAssertEqual(computed, expectedHex)

        let sumsText = """
        # Release checksums
        1111111111111111111111111111111111111111111111111111111111111111  Voice.Contro1-0.7.5-build45.dmg
        \(expectedHex.uppercased())  *Voice.Contro1-0.7.5-build45.zip
        """
        XCTAssertEqual(
            GitHubUpdateSecurity.parseChecksum(from: sumsText, matchingFileName: "Voice.Contro1-0.7.5-build45.zip"),
            expectedHex
        )
        XCTAssertNil(GitHubUpdateSecurity.parseChecksum(from: sumsText, matchingFileName: "Missing.zip"))
    }

    func testAppUpdateManagerStateTransitionsRateLimitSkipSHA256AndInstallModes() async throws {
        let suiteName = "AppUpdateManagerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppUpdateMgr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let archivePayload = Data("valid signed archive bytes".utf8)
        let archiveSHA = SHA256.hash(data: archivePayload).map { String(format: "%02x", $0) }.joined()

        let fetcher = MockUpdateHTTPFetcher()
        let downloader = MockUpdateAssetDownloader()
        let installer = MockUpdateBundleInstaller()

        let clockNow = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_796_600_000))
        var terminatedCount = 0

        let manager = AppUpdateManager(
            repository: "Left2y/voice-contro1",
            currentVersion: AppSemanticVersion(major: 0, minor: 7, patch: 4, buildNumber: 44),
            bundleURL: URL(fileURLWithPath: "/Applications/Voice Contro1.app"),
            bundleID: AppUpdateManager.expectedBundleID,
            userDefaults: defaults,
            httpFetcher: fetcher,
            downloader: downloader,
            installer: installer,
            tempRootURL: tempRoot,
            nowProvider: { clockNow.withLock { $0 } },
            terminateHandler: { terminatedCount += 1 },
            urlOpener: { _ in }
        )
        defer { manager.invalidate() }

        // 1. Up-to-date response & 24h auto-check throttle
        fetcher.setHandler { _ in
            UpdateHTTPResponse(statusCode: 200, data: Self.releaseJSON(tag: "v0.7.4", build: 44, sha256: archiveSHA), headers: [:])
        }
        manager.checkForUpdates(userInitiated: true)
        try await waitUntil {
            if case .upToDate = manager.state { return true }
            return false
        }
        XCTAssertFalse(manager.hasAvailableUpdateBadge)
        let fetchCountAfterFirst = fetcher.requestedURLs.count

        // 1 hour later -> throttled
        clockNow.withLock { $0 = $0.addingTimeInterval(3600) }
        manager.checkForUpdatesIfDue()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(fetcher.requestedURLs.count, fetchCountAfterFirst)

        // 25 hours later + rate limit check
        clockNow.withLock { $0 = $0.addingTimeInterval(25 * 3600) }
        fetcher.setHandler { _ in
            UpdateHTTPResponse(
                statusCode: 403,
                data: Data(#"{"message":"API rate limit exceeded"}"#.utf8),
                headers: ["x-ratelimit-remaining": "0"]
            )
        }
        manager.checkForUpdates(userInitiated: true)
        try await waitUntil {
            if case .failed = manager.state { return true }
            return false
        }
        if case let .failed(msg, _) = manager.state {
            XCTAssertTrue(msg.contains("限流"))
        } else {
            XCTFail("Expected rate-limit failure state")
        }

        // 2. Available v0.7.5 + Skip + User override
        fetcher.setHandler { _ in
            UpdateHTTPResponse(statusCode: 200, data: Self.releaseJSON(tag: "v0.7.5", build: 45, sha256: archiveSHA), headers: [:])
        }
        manager.checkForUpdates(userInitiated: true)
        try await waitUntil {
            if case .available = manager.state { return true }
            return false
        }
        XCTAssertEqual(manager.availableUpdateTag, "v0.7.5")

        if case let .available(rel) = manager.state {
            manager.skipRelease(rel)
            XCTAssertNil(manager.availableUpdateTag)
            XCTAssertEqual(manager.skippedVersionTag, "v0.7.5")
        }

        // Background auto check respects skipped version
        clockNow.withLock { $0 = $0.addingTimeInterval(25 * 3600) }
        manager.checkForUpdatesIfDue()
        try await waitUntil { fetcher.requestedURLs.count >= fetchCountAfterFirst + 3 }
        try await Task.sleep(for: .milliseconds(25))
        if case .upToDate = manager.state {} else {
            XCTFail("Background check should keep skipped version suppressed")
        }

        // User-initiated check surfaces skipped version again
        manager.checkForUpdates(userInitiated: true)
        try await waitUntil {
            if case .available = manager.state { return true }
            return false
        }
        XCTAssertNil(manager.skippedVersionTag)

        // 3. SHA-256 mismatch fails cleanly and deletes temp file
        downloader.setPayload(Data("corrupted bytes".utf8))
        manager.downloadAndPrepareUpdate()
        try await waitUntil {
            if case .failed = manager.state { return true }
            return false
        }
        if case let .failed(msg, rel) = manager.state {
            XCTAssertTrue(msg.contains("SHA-256"))
            XCTAssertEqual(rel?.tagName, "v0.7.5")
        }
        let leftover = try FileManager.default.contentsOfDirectory(at: tempRoot, includingPropertiesForKeys: nil)
        XCTAssertTrue(leftover.isEmpty, "Corrupted update temp directory must be cleaned immediately")

        // 4. Matching SHA-256 + revealDownload fallback mode
        downloader.setPayload(archivePayload)
        installer.canInPlace = false
        manager.downloadAndPrepareUpdate()
        try await waitUntil {
            if case let .readyToInstall(_, _, mode) = manager.state, mode == .revealDownload { return true }
            return false
        }
        manager.installPreparedUpdate()
        XCTAssertEqual(installer.revealedFileNames, ["Voice.Contro1-0.7.5-build45.zip"])
        XCTAssertEqual(terminatedCount, 0)

        // 5. Matching SHA-256 + inPlaceReplace mode
        installer.canInPlace = true
        let stagedAppURL = tempRoot.appendingPathComponent("Voice Contro1.app")
        installer.stagedAppToReturn = stagedAppURL
        manager.downloadAndPrepareUpdate()
        try await waitUntil {
            if case let .readyToInstall(_, _, mode) = manager.state, mode == .inPlaceReplace { return true }
            return false
        }
        manager.installPreparedUpdate()
        XCTAssertEqual(installer.launchedReplacements.count, 1)
        XCTAssertEqual(installer.launchedReplacements.first?.target.path, "/Applications/Voice Contro1.app")
        XCTAssertEqual(terminatedCount, 1)
    }

    func testSystemUpdateBundleInstallerPathGuards() {
        let installer = SystemUpdateBundleInstaller()
        XCTAssertFalse(installer.canInstallInPlace(targetBundleURL: URL(fileURLWithPath: "/Volumes/Voice Contro1/Voice Contro1.app")))
        XCTAssertFalse(installer.canInstallInPlace(targetBundleURL: URL(fileURLWithPath: "/Users/dev/Library/Developer/Xcode/DerivedData/abc/Voice Contro1.app")))
        XCTAssertFalse(installer.canInstallInPlace(targetBundleURL: URL(fileURLWithPath: "/Users/dev/project/.build/Release/Voice Contro1.app")))
        XCTAssertFalse(installer.canInstallInPlace(targetBundleURL: URL(fileURLWithPath: "/tmp/Voice Contro1.app")))
        XCTAssertFalse(installer.canInstallInPlace(targetBundleURL: URL(fileURLWithPath: "/nonexistent/Voice Contro1.app")))
    }

    func testSystemUpdateBundleInstallerNormalizesNestedAppAndRejectsMismatchOrDowngrade() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppInstallerTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let archiveURL = tempRoot.appendingPathComponent("Voice.Contro1-0.7.5-build45.zip")
        try Data("zip-bytes".utf8).write(to: archiveURL)

        let fixtureState = OSAllocatedUnfairLock(initialState: (bundleID: AppUpdateManager.expectedBundleID, short: "0.7.5", build: "45"))
        let runner = MockUpdateCommandRunner { executablePath, arguments in
            if executablePath == "/usr/bin/ditto", arguments.count >= 3 {
                let stagingRoot = URL(fileURLWithPath: arguments[2], isDirectory: true)
                let nestedApp = stagingRoot.appendingPathComponent("ReleaseBundle/Voice Contro1.app", isDirectory: true)
                let macOSDir = nestedApp.appendingPathComponent("Contents/MacOS", isDirectory: true)
                try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
                let executable = macOSDir.appendingPathComponent("Voice Contro1")
                try Data("#!/bin/sh\n".utf8).write(to: executable)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

                let cfg = fixtureState.withLock { $0 }
                let plist: [String: Any] = [
                    "CFBundleIdentifier": cfg.bundleID,
                    "CFBundleExecutable": "Voice Contro1",
                    "CFBundleShortVersionString": cfg.short,
                    "CFBundleVersion": cfg.build
                ]
                let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try plistData.write(to: nestedApp.appendingPathComponent("Contents/Info.plist"))
            }
            return CommandOutput(exitCode: 0, stdout: "", stderr: "")
        }

        let installer = SystemUpdateBundleInstaller(commandRunner: runner)
        let minVersion = AppSemanticVersion(major: 0, minor: 7, patch: 4, buildNumber: 44)
        let stagedApp = try await installer.prepareStagedApp(
            archiveURL: archiveURL,
            assetKind: .zip,
            expectedBundleID: AppUpdateManager.expectedBundleID,
            expectedMinimumVersion: minVersion
        )
        XCTAssertEqual(stagedApp.lastPathComponent, "Voice Contro1.app")
        XCTAssertEqual(stagedApp.deletingLastPathComponent().lastPathComponent, "staged")
        XCTAssertEqual(stagedApp.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL, tempRoot.standardizedFileURL)
        XCTAssertEqual(runner.invocations.map(\.executablePath), ["/usr/bin/ditto", "/usr/bin/codesign"])
        XCTAssertEqual(runner.invocations.last?.arguments, ["--verify", "--deep", "--strict", stagedApp.path])

        // Mismatched bundle ID must be rejected
        fixtureState.withLock { $0 = ("com.evil.spoof", "0.7.5", "45") }
        do {
            _ = try await installer.prepareStagedApp(
                archiveURL: archiveURL,
                assetKind: .zip,
                expectedBundleID: AppUpdateManager.expectedBundleID,
                expectedMinimumVersion: minVersion
            )
            XCTFail("Expected bundleIdentifierMismatch error")
        } catch let error as AppUpdateError {
            XCTAssertEqual(error, .bundleIdentifierMismatch(expected: AppUpdateManager.expectedBundleID, actual: "com.evil.spoof"))
        }

        // Downgrade must be rejected
        fixtureState.withLock { $0 = (AppUpdateManager.expectedBundleID, "0.7.3", "43") }
        do {
            _ = try await installer.prepareStagedApp(
                archiveURL: archiveURL,
                assetKind: .zip,
                expectedBundleID: AppUpdateManager.expectedBundleID,
                expectedMinimumVersion: minVersion
            )
            XCTFail("Expected versionDowngradeRejected error")
        } catch let error as AppUpdateError {
            XCTAssertEqual(error, .versionDowngradeRejected)
        }
    }

    func testCheckForUpdatesFromReadyToInstallCleansTempDirectory() async throws {
        let suiteName = "AppUpdateManagerTests.Cleanup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AppUpdateCleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let payload = Data("clean archive payload".utf8)
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let fetcher = MockUpdateHTTPFetcher()
        fetcher.setHandler { _ in
            UpdateHTTPResponse(statusCode: 200, data: Self.releaseJSON(tag: "v0.7.5", build: 45, sha256: sha), headers: [:])
        }
        let downloader = MockUpdateAssetDownloader()
        downloader.setPayload(payload)
        let installer = MockUpdateBundleInstaller()
        installer.canInPlace = false

        let manager = AppUpdateManager(
            currentVersion: AppSemanticVersion(major: 0, minor: 7, patch: 4, buildNumber: 44),
            userDefaults: defaults,
            httpFetcher: fetcher,
            downloader: downloader,
            installer: installer,
            tempRootURL: tempRoot
        )
        defer { manager.invalidate() }

        manager.checkForUpdates(userInitiated: true)
        try await waitUntil {
            if case .available = manager.state { return true }
            return false
        }
        manager.downloadAndPrepareUpdate()
        try await waitUntil {
            if case .readyToInstall = manager.state { return true }
            return false
        }
        let contentsBeforeRecheck = try FileManager.default.contentsOfDirectory(at: tempRoot, includingPropertiesForKeys: nil)
        XCTAssertFalse(contentsBeforeRecheck.isEmpty)

        manager.checkForUpdates(userInitiated: true)
        try await waitUntil {
            if case .available = manager.state { return true }
            return false
        }
        let contentsAfterRecheck = try FileManager.default.contentsOfDirectory(at: tempRoot, includingPropertiesForKeys: nil)
        XCTAssertTrue(contentsAfterRecheck.isEmpty, "Rechecking for updates must clean up abandoned staged temp files")
    }

    func testControlCenterWindowControllerOpensUpdatesDestinationAndSuspendsMonitorsWhenClosed() throws {
        let suiteName = "AppUpdateManagerTests.ControlCenter.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults,
            registersDefaultPlugins: false
        )
        for plugin in NotchMixerAppDelegate.makeBuiltInPlugins(for: model, userDefaults: defaults) {
            model.pluginRegistry.register(plugin)
        }

        let controller = ControlCenterWindowController(model: model)
        defer { controller.invalidate() }

        controller.show(destination: .updates)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.destinationForTesting, .updates)
        XCTAssertTrue(model.pluginRegistry.isSurfaceActive(.desktopWindow))
        XCTAssertEqual(model.visualRefreshCoordinator.activeMonitorCount, 0)
        XCTAssertFalse(model.visualRefreshCoordinator.isTimerRunning)

        controller.show(destination: .plugin(AudioMixerPlugin.pluginID))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        controller.closeWindow()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(model.pluginRegistry.isSurfaceActive(.desktopWindow))
        XCTAssertEqual(model.visualRefreshCoordinator.activeMonitorCount, 0)
        XCTAssertFalse(model.visualRefreshCoordinator.isTimerRunning)
    }

    private func waitUntil(timeout: Duration = .seconds(2), condition: @escaping @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            if clock.now >= deadline {
                XCTFail("Timed out waiting for async updater state condition")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    nonisolated private static func releaseJSON(tag: String, build: Int, sha256: String) -> Data {
        let versionNoV = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let json = """
        {
          "tag_name": "\(tag)",
          "name": "Voice Contro1 \(tag) (Build \(build))",
          "body": "Notes for \(tag)",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-07T01:00:00Z",
          "html_url": "https://github.com/Left2y/voice-contro1/releases/tag/\(tag)",
          "assets": [
            {
              "name": "Voice.Contro1-\(versionNoV)-build\(build).zip",
              "size": 7200000,
              "digest": "sha256:\(sha256)",
              "browser_download_url": "https://github.com/Left2y/voice-contro1/releases/download/\(tag)/Voice.Contro1-\(versionNoV)-build\(build).zip"
            }
          ]
        }
        """
        return Data(json.utf8)
    }
}

private final class MockUpdateHTTPFetcher: UpdateHTTPFetching, @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var requestedURLs: [URL] = []
        var handler: (@Sendable (URL) throws -> UpdateHTTPResponse)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var requestedURLs: [URL] {
        state.withLock { $0.requestedURLs }
    }

    func setHandler(_ handler: @escaping @Sendable (URL) throws -> UpdateHTTPResponse) {
        state.withLock { $0.handler = handler }
    }

    func fetch(url: URL) async throws -> UpdateHTTPResponse {
        let handler = state.withLock { s -> (@Sendable (URL) throws -> UpdateHTTPResponse)? in
            s.requestedURLs.append(url)
            return s.handler
        }
        guard let handler else {
            return UpdateHTTPResponse(statusCode: 404, data: Data(), headers: [:])
        }
        return try handler(url)
    }
}

private final class MockUpdateAssetDownloader: UpdateAssetDownloading, @unchecked Sendable {
    private let payloadLock = OSAllocatedUnfairLock(initialState: Data())

    func setPayload(_ data: Data) {
        payloadLock.withLock { $0 = data }
    }

    func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (_ progress: Double, _ writtenBytes: Int64, _ totalBytes: Int64) -> Void
    ) async throws -> URL {
        let data = payloadLock.withLock { $0 }
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destinationURL)
        onProgress(0.5, Int64(data.count / 2), Int64(data.count))
        onProgress(1.0, Int64(data.count), Int64(data.count))
        return destinationURL
    }
}

private final class MockUpdateBundleInstaller: UpdateBundleInstalling, @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var canInPlace = true
        var stagedAppToReturn: URL?
        var launchedReplacements: [(staged: URL, target: URL, pid: pid_t)] = []
        var revealedFileNames: [String] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var canInPlace: Bool {
        get { state.withLock { $0.canInPlace } }
        set { state.withLock { $0.canInPlace = newValue } }
    }

    var stagedAppToReturn: URL? {
        get { state.withLock { $0.stagedAppToReturn } }
        set { state.withLock { $0.stagedAppToReturn = newValue } }
    }

    var launchedReplacements: [(staged: URL, target: URL, pid: pid_t)] {
        state.withLock { $0.launchedReplacements }
    }

    var revealedFileNames: [String] {
        state.withLock { $0.revealedFileNames }
    }

    func canInstallInPlace(targetBundleURL: URL) -> Bool {
        state.withLock { $0.canInPlace }
    }

    func prepareStagedApp(
        archiveURL: URL,
        assetKind: GitHubReleaseAssetKind,
        expectedBundleID: String,
        expectedMinimumVersion: AppSemanticVersion
    ) async throws -> URL {
        if let custom = state.withLock({ $0.stagedAppToReturn }) {
            try? FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
            return custom
        }
        return archiveURL
    }

    func launchInPlaceReplacement(stagedAppURL: URL, targetAppURL: URL, currentPID: pid_t) throws {
        state.withLock { $0.launchedReplacements.append((stagedAppURL, targetAppURL, currentPID)) }
    }

    @MainActor
    func revealDownloadedArchive(archiveURL: URL, preferredFileName: String) throws -> URL {
        state.withLock { $0.revealedFileNames.append(preferredFileName) }
        return archiveURL
    }
}

private final class MockUpdateCommandRunner: CommandRunning, @unchecked Sendable {
    struct Invocation: Sendable {
        let executablePath: String
        let arguments: [String]
    }

    private let handler: @Sendable (String, [String]) throws -> CommandOutput
    private let lock = OSAllocatedUnfairLock(initialState: [Invocation]())

    var invocations: [Invocation] {
        lock.withLock { $0 }
    }

    init(handler: @escaping @Sendable (String, [String]) throws -> CommandOutput) {
        self.handler = handler
    }

    func run(executablePath: String, arguments: [String], timeout: TimeInterval) async throws -> CommandOutput {
        lock.withLock { $0.append(Invocation(executablePath: executablePath, arguments: arguments)) }
        return try handler(executablePath, arguments)
    }
}
