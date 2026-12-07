import Foundation
import os
import XCTest
@testable import NotchMixer

@MainActor
final class SmartCleanerTests: XCTestCase {
    // MARK: - 1. Dry-Run Exact Byte Calculation

    func testDryRunCalculatesExactByteCountsWithoutDeleting() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let derivedFile1 = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AppA/build.dat")
        let derivedFile2 = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AppB/index.bin")
        let simFile = home.appendingPathComponent("Library/Developer/CoreSimulator/Caches/dyld.cache")
        let brewFile = home.appendingPathComponent("Library/Caches/Homebrew/pkg.tar.gz")
        let npmFile = home.appendingPathComponent(".npm/_cacache/content-v2/sha512/aa")
        let pnpmFile = home.appendingPathComponent("Library/pnpm/store/v3/files/01")
        let yarnFile = home.appendingPathComponent("Library/Caches/Yarn/v6/pkg.tgz")
        let pipFile = home.appendingPathComponent("Library/Caches/pip/wheels/pkg.whl")
        let uvFile = home.appendingPathComponent("Library/Caches/uv/archive/mod.tar")
        let cargoFile = home.appendingPathComponent(".cargo/registry/cache/crate.crate")
        let trashFile = home.appendingPathComponent(".Trash/old-file.txt")

        try writeExactBytes(128, to: derivedFile1)
        try writeExactBytes(256, to: derivedFile2)
        try writeExactBytes(64, to: simFile)
        try writeExactBytes(512, to: brewFile)
        try writeExactBytes(100, to: npmFile)
        try writeExactBytes(200, to: pnpmFile)
        try writeExactBytes(300, to: yarnFile)
        try writeExactBytes(150, to: pipFile)
        try writeExactBytes(250, to: uvFile)
        try writeExactBytes(400, to: cargoFile)
        try writeExactBytes(75, to: trashFile)

        // Create an external directory with 9,999 bytes and link it inside DerivedData.
        // The scanner must never follow symlinks outside the cache directory.
        let outsideTarget = tempRoot.appendingPathComponent("OutsideTarget", isDirectory: true)
        try writeExactBytes(9_999, to: outsideTarget.appendingPathComponent("secret.bin"))
        let symlinkInsideDerived = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/external_link")
        try FileManager.default.createSymbolicLink(at: symlinkInsideDerived, withDestinationURL: outsideTarget)

        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )
        let scanner = DevCacheScanner(
            homeDirectory: home,
            busyGuard: BusyProcessGuard(provider: MockRunningProcessProvider(names: [])),
            whitelistStore: whitelist,
            trashRouter: RecordingTrashRouter(mockTrashDirectory: tempRoot.appendingPathComponent("MockTrash"))
        )

        let candidates = try await scanner.scan()
        XCTAssertEqual(candidates.count, 10)

        let byCategory = Dictionary(uniqueKeysWithValues: candidates.map { ($0.category, $0) })

        XCTAssertEqual(byCategory[.xcodeDerivedData]?.sizeBytes, 384)
        XCTAssertEqual(byCategory[.xcodeDerivedData]?.itemCount, 3) // 2 regular files + 1 symlink entry
        XCTAssertEqual(byCategory[.xcodeDerivedData]?.status, .ready)
        XCTAssertEqual(byCategory[.xcodeDerivedData]?.isSelected, true)

        XCTAssertEqual(byCategory[.coreSimulatorCaches]?.sizeBytes, 64)
        XCTAssertEqual(byCategory[.homebrewCache]?.sizeBytes, 512)
        XCTAssertEqual(byCategory[.npmCache]?.sizeBytes, 100)
        XCTAssertEqual(byCategory[.pnpmStore]?.sizeBytes, 200)
        XCTAssertEqual(byCategory[.yarnCache]?.sizeBytes, 300)
        XCTAssertEqual(byCategory[.pipCache]?.sizeBytes, 150)
        XCTAssertEqual(byCategory[.uvCache]?.sizeBytes, 250)
        XCTAssertEqual(byCategory[.cargoCache]?.sizeBytes, 400)

        XCTAssertEqual(byCategory[.userTrash]?.sizeBytes, 75)
        XCTAssertEqual(byCategory[.userTrash]?.itemCount, 1)
        XCTAssertEqual(byCategory[.userTrash]?.isSelected, false) // Trash never pre-selected

        // Dry-Run must not delete any file.
        for file in [derivedFile1, derivedFile2, simFile, brewFile, npmFile, pnpmFile, yarnFile, pipFile, uvFile, cargoFile, trashFile] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "Dry-Run deleted \(file.path)")
        }
    }

    // MARK: - 2. BusyProcessGuard

    func testBusyProcessGuardMarksActiveToolCachesSkippedBusy() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let derivedFile = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/build.o")
        let simFile = home.appendingPathComponent("Library/Developer/CoreSimulator/Caches/sim.bin")
        let cargoFile = home.appendingPathComponent(".cargo/registry/cache/foo.crate")
        let uvFile = home.appendingPathComponent("Library/Caches/uv/wheel.whl")
        let brewFile = home.appendingPathComponent("Library/Caches/Homebrew/bottle.tar.gz")

        try writeExactBytes(120, to: derivedFile)
        try writeExactBytes(120, to: simFile)
        try writeExactBytes(120, to: cargoFile)
        try writeExactBytes(120, to: uvFile)
        try writeExactBytes(120, to: brewFile)

        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )
        let trashRouter = RecordingTrashRouter(mockTrashDirectory: tempRoot.appendingPathComponent("MockTrash"))
        let busyState = MutableMockRunningProcessProvider(names: ["xcodebuild", "cargo", "uv"])

        let scanner = DevCacheScanner(
            homeDirectory: home,
            busyGuard: BusyProcessGuard(provider: busyState),
            whitelistStore: whitelist,
            trashRouter: trashRouter
        )

        let candidates = try await scanner.scan()
        let byCategory = Dictionary(uniqueKeysWithValues: candidates.map { ($0.category, $0) })

        XCTAssertEqual(byCategory[.xcodeDerivedData]?.status, .skippedBusy("xcodebuild"))
        XCTAssertEqual(byCategory[.xcodeDerivedData]?.isSelected, false)

        XCTAssertEqual(byCategory[.coreSimulatorCaches]?.status, .skippedBusy("xcodebuild"))
        XCTAssertEqual(byCategory[.coreSimulatorCaches]?.isSelected, false)

        XCTAssertEqual(byCategory[.cargoCache]?.status, .skippedBusy("cargo"))
        XCTAssertEqual(byCategory[.cargoCache]?.isSelected, false)

        XCTAssertEqual(byCategory[.uvCache]?.status, .skippedBusy("uv"))
        XCTAssertEqual(byCategory[.uvCache]?.isSelected, false)

        XCTAssertEqual(byCategory[.homebrewCache]?.status, .ready)
        XCTAssertEqual(byCategory[.homebrewCache]?.isSelected, true)

        // TOCTOU safety: if `brew` launches after Dry-Run scan before Clean confirmation,
        // `clean` re-checks running tools and refuses to trash Homebrew cache.
        busyState.setNames(["xcodebuild", "cargo", "uv", "brew"])
        let report = try await scanner.clean(candidates: candidates)
        XCTAssertNil(report.cacheCleanResult)
        XCTAssertTrue(FileManager.default.fileExists(atPath: brewFile.path))
        XCTAssertTrue(trashRouter.trashedURLs.isEmpty)
    }

    // MARK: - 3. Whitelist Fail-Closed on Corruption

    func testWhitelistFailsClosedWhenJSONCorrupted() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let brewFile = home.appendingPathComponent("Library/Caches/Homebrew/bottle.tar.gz")
        try writeExactBytes(500, to: brewFile)

        let whitelistURL = tempRoot.appendingPathComponent("whitelist.json")
        try Data("{corrupted-json-not-valid".utf8).write(to: whitelistURL)

        let whitelist = CleanerWhitelistStore(fileURL: whitelistURL, homeDirectory: home)
        if case .corrupted = whitelist.loadState() {
            // Expected
        } else {
            XCTFail("Expected corrupted state when whitelist JSON is malformed")
        }

        XCTAssertThrowsError(try whitelist.loadPathsOrThrow()) { error in
            guard case CleanerWhitelistError.corrupted = error else {
                XCTFail("Expected CleanerWhitelistError.corrupted, got \(error)")
                return
            }
        }

        let trashRouter = RecordingTrashRouter(mockTrashDirectory: tempRoot.appendingPathComponent("MockTrash"))
        let devScanner = DevCacheScanner(
            homeDirectory: home,
            busyGuard: BusyProcessGuard(provider: MockRunningProcessProvider(names: [])),
            whitelistStore: whitelist,
            trashRouter: trashRouter
        )

        let candidate = CleanCandidate(
            id: CleanCategory.homebrewCache.rawValue,
            category: .homebrewCache,
            title: "Homebrew 缓存",
            path: brewFile.deletingLastPathComponent().path,
            sizeBytes: 500,
            itemCount: 1,
            safetyTier: .safeCache,
            status: .ready,
            isSelected: true
        )

        do {
            _ = try await devScanner.clean(candidates: [candidate])
            XCTFail("DevCacheScanner.clean must refuse execution when whitelist is corrupted")
        } catch let error as CleanerWhitelistError {
            guard case .corrupted = error else {
                return XCTFail("Expected .corrupted, got \(error)")
            }
        }

        // Also test AppResidualScanner and SmartCleanerStore fail-closed behavior.
        let appURL = try makeSampleApp(
            at: tempRoot.appendingPathComponent("Applications/SampleApp.app"),
            bundleID: "com.example.SampleApp",
            name: "SampleApp"
        )
        let appScanner = AppResidualScanner(
            homeDirectory: home,
            installedAppProvider: StaticInstalledAppProvider(apps: []),
            whitelistStore: whitelist,
            trashRouter: trashRouter
        )
        let plan = AppUninstallPlan(
            appURL: appURL,
            appName: "SampleApp",
            bundleID: "com.example.SampleApp",
            appSizeBytes: 100,
            safeResiduals: [],
            personalData: [],
            sharedKeptPaths: [],
            configReferences: [],
            isProtectedSystemApp: false,
            protectionReason: nil
        )
        XCTAssertThrowsError(try appScanner.executeUninstall(plan: plan)) { error in
            guard case CleanerWhitelistError.corrupted = error else {
                XCTFail("Expected .corrupted, got \(error)")
                return
            }
        }

        let suiteName = "SmartCleanerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SmartCleanerStore(
            homeDirectory: home,
            devCacheScanner: devScanner,
            appResidualScanner: appScanner,
            whitelistStore: whitelist,
            auditLogStore: CleanerAuditLogStore(fileURL: tempRoot.appendingPathComponent("audit.json")),
            moCLIDetector: MockMoCLIDetector(path: nil),
            defaults: defaults,
            categoriesDefaultsKey: "test.categories"
        )

        XCTAssertNotNil(store.whitelistCorruptedMessage)
        XCTAssertFalse(store.prepareCacheCleanPreview())
        await store.confirmCacheClean()

        XCTAssertTrue(FileManager.default.fileExists(atPath: brewFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: appURL.path))
        XCTAssertTrue(trashRouter.trashedURLs.isEmpty)
    }

    // MARK: - 4. Built-in System & /Volumes/*/.Trashes Protection

    func testBuiltInSystemAndVolumeTrashPathsAreRejected() throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )

        let forbiddenPaths = [
            "/",
            "/System",
            "/System/Library/Caches",
            "/usr",
            "/usr/local/bin",
            "/bin",
            "/bin/sh",
            "/sbin",
            "/Library/LaunchDaemons",
            "/Library/LaunchDaemons/com.example.daemon.plist",
            "/Volumes/ExternalUSB/.Trashes",
            "/Volumes/Macintosh HD/.Trashes/501",
            home.appendingPathComponent("Desktop/secret.txt").path,
            home.appendingPathComponent("Documents/taxes.pdf").path
        ]

        for path in forbiddenPaths {
            XCTAssertThrowsError(
                try whitelist.assertSafeToOperate(
                    on: URL(fileURLWithPath: path),
                    userWhitelist: []
                ),
                "Path should be blocked: \(path)"
            )
        }

        // Symlink pointing to /System or /Volumes/Disk/.Trashes must also be rejected.
        let systemSymlink = tempRoot.appendingPathComponent("link-to-system")
        try FileManager.default.createSymbolicLink(
            at: systemSymlink,
            withDestinationURL: URL(fileURLWithPath: "/System")
        )
        XCTAssertThrowsError(
            try whitelist.assertSafeToOperate(on: systemSymlink, userWhitelist: [])
        )

        // Local user ~/.Trash is permitted while /Volumes/*/.Trashes is rejected.
        let localUserTrash = home.appendingPathComponent(".Trash")
        XCTAssertNoThrow(
            try whitelist.assertSafeToOperate(on: localUserTrash, userWhitelist: [])
        )

        // User-whitelisted folder protects itself, its children, AND its parent container.
        let customChild = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/ImportantApp")
        try FileManager.default.createDirectory(at: customChild, withIntermediateDirectories: true)
        let savedWhitelist = try whitelist.addPath(customChild.path)

        XCTAssertThrowsError(
            try whitelist.assertSafeToOperate(on: customChild, userWhitelist: savedWhitelist)
        )
        XCTAssertThrowsError(
            try whitelist.assertSafeToOperate(
                on: customChild.appendingPathComponent("build.db"),
                userWhitelist: savedWhitelist
            )
        )
        XCTAssertThrowsError(
            try whitelist.assertSafeToOperate(
                on: customChild.deletingLastPathComponent(),
                userWhitelist: savedWhitelist
            )
        )
    }

    // MARK: - 5. App Residual Scanner, Personal Data Preservation & Trash Routing

    func testAppResidualScannerKeepsPersonalDataUnselectedAndRoutesToTrash() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appsDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        let targetAppURL = try makeSampleApp(
            at: appsDir.appendingPathComponent("SampleApp.app"),
            bundleID: "com.acme.SampleApp",
            name: "SampleApp"
        )
        try writeExactBytes(1024, to: targetAppURL.appendingPathComponent("Contents/MacOS/SampleApp"))

        // Second installed companion app (`com.acme.SampleApp.shared`) shares
        // `~/Library/Caches/com.acme.SampleApp.shared` — must be kept in `sharedKeptPaths`.
        let sharedSiblingURL = try makeSampleApp(
            at: appsDir.appendingPathComponent("SampleAppShared.app"),
            bundleID: "com.acme.SampleApp.shared",
            name: "SampleAppShared"
        )

        // Safe residuals (should default to selected)
        let cacheItem = home.appendingPathComponent("Library/Caches/com.acme.SampleApp/cache.db")
        let savedStateItem = home.appendingPathComponent("Library/Saved Application State/com.acme.SampleApp.savedState/data.data")
        let logItem = home.appendingPathComponent("Library/Logs/SampleApp/app.log")
        let launchAgentItem = home.appendingPathComponent("Library/LaunchAgents/com.acme.SampleApp.helper.plist")

        try writeExactBytes(200, to: cacheItem)
        try writeExactBytes(120, to: savedStateItem)
        try writeExactBytes(80, to: logItem)
        try writeExactBytes(60, to: launchAgentItem)

        // Personal data (MUST default to unselected — kept by default!)
        let containerItem = home.appendingPathComponent("Library/Containers/com.acme.SampleApp/Data/notes.txt")
        let appSupportItem = home.appendingPathComponent("Library/Application Support/SampleApp/user.sqlite")
        let prefsItem = home.appendingPathComponent("Library/Preferences/com.acme.SampleApp.plist")

        try writeExactBytes(500, to: containerItem)
        try writeExactBytes(700, to: appSupportItem)
        try writeExactBytes(90, to: prefsItem)

        // Shared path used by sibling app (`com.acme.SampleApp.shared`) — must be kept in sharedKeptPaths.
        let sharedByOtherAppCache = home.appendingPathComponent("Library/Caches/com.acme.SampleApp.shared/blob.dat")
        try writeExactBytes(40, to: sharedByOtherAppCache)

        // Read-only config references (~/.zshrc, ~/.claude/settings.json, ~/.codex/config.toml)
        let zshrcURL = home.appendingPathComponent(".zshrc")
        let claudeURL = home.appendingPathComponent(".claude/settings.json")
        let codexURL = home.appendingPathComponent(".codex/config.toml")
        let zshrcOriginal = "export PATH=\"/Applications/SampleApp.app/Contents/MacOS:$PATH\"\n"
        let claudeOriginal = "{\n  \"allowedApps\": [\"com.acme.SampleApp\"]\n}\n"
        let codexOriginal = "[tools]\nsample = \"SampleApp\"\n"

        try FileManager.default.createDirectory(at: claudeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try zshrcOriginal.write(to: zshrcURL, atomically: true, encoding: .utf8)
        try claudeOriginal.write(to: claudeURL, atomically: true, encoding: .utf8)
        try codexOriginal.write(to: codexURL, atomically: true, encoding: .utf8)

        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )
        let trashRouter = RecordingTrashRouter(mockTrashDirectory: tempRoot.appendingPathComponent("MockTrash"))
        let installedApps = StaticInstalledAppProvider(apps: [
            InstalledAppInfo(bundleID: "com.acme.SampleApp", appName: "SampleApp", bundleURL: targetAppURL),
            InstalledAppInfo(bundleID: "com.acme.SampleApp.shared", appName: "SampleAppShared", bundleURL: sharedSiblingURL)
        ])

        let scanner = AppResidualScanner(
            homeDirectory: home,
            installedAppProvider: installedApps,
            whitelistStore: whitelist,
            trashRouter: trashRouter
        )

        let plan = try await scanner.analyze(appURL: targetAppURL)
        XCTAssertEqual(plan.appName, "SampleApp")
        XCTAssertEqual(plan.bundleID, "com.acme.SampleApp")
        XCTAssertFalse(plan.isProtectedSystemApp)

        // Safe residuals default selected
        XCTAssertEqual(plan.safeResiduals.count, 4)
        XCTAssertTrue(plan.safeResiduals.allSatisfy { $0.safetyTier == .safeCache && $0.isSelected })

        // Personal data default UNSELECTED
        XCTAssertEqual(plan.personalData.count, 3)
        XCTAssertTrue(plan.personalData.allSatisfy { $0.safetyTier == .personalData && !$0.isSelected })

        // Shared paths detected & excluded from candidates
        let sharedCacheDirPath = home.appendingPathComponent("Library/Caches/com.acme.SampleApp.shared").path
        XCTAssertTrue(plan.sharedKeptPaths.contains(sharedCacheDirPath))
        XCTAssertFalse(plan.safeResiduals.contains(where: { $0.path == sharedCacheDirPath }))

        // Config references reported read-only
        XCTAssertTrue(plan.configReferences.contains(where: { $0.contains(".zshrc") }))
        XCTAssertTrue(plan.configReferences.contains(where: { $0.contains(".claude/settings.json") }))
        XCTAssertTrue(plan.configReferences.contains(where: { $0.contains(".codex/config.toml") }))

        // Execute uninstall with default selections (safe residuals + .app only)
        let result = try scanner.executeUninstall(plan: plan, includeAppBundle: true)
        XCTAssertTrue(result.routedToTrash)

        // App bundle + 4 safe residuals were routed through TrashRouter
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetAppURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheItem.deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedStateItem.deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: logItem.deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: launchAgentItem.path))
        XCTAssertEqual(trashRouter.trashedURLs.count, 5)

        // Personal data & shared folder MUST remain untouched on disk
        XCTAssertTrue(FileManager.default.fileExists(atPath: containerItem.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: appSupportItem.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: prefsItem.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedByOtherAppCache.path))

        // Config files MUST NEVER be edited
        XCTAssertEqual(try String(contentsOf: zshrcURL, encoding: .utf8), zshrcOriginal)
        XCTAssertEqual(try String(contentsOf: claudeURL, encoding: .utf8), claudeOriginal)
        XCTAssertEqual(try String(contentsOf: codexURL, encoding: .utf8), codexOriginal)
    }

    // MARK: - 6. Timeout & Cancellation

    func testTimeoutCancellationStopsSlowScansCleanly() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let derivedDir = home.appendingPathComponent("Library/Developer/Xcode/DerivedData", isDirectory: true)
        let brewDir = home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
        try writeExactBytes(128, to: derivedDir.appendingPathComponent("a.bin"))
        try writeExactBytes(256, to: brewDir.appendingPathComponent("b.tar"))

        let slowSizer = SlowDirectorySizer(slowPathSubstring: "DerivedData", delay: .milliseconds(500))
        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )

        // Per-target timeout: DerivedData times out at 50ms while Homebrew finishes cleanly.
        let perTargetScanner = DevCacheScanner(
            homeDirectory: home,
            targets: [
                DevCacheTarget(category: .xcodeDerivedData, relativePath: "Library/Developer/Xcode/DerivedData"),
                DevCacheTarget(category: .homebrewCache, relativePath: "Library/Caches/Homebrew")
            ],
            perTargetTimeout: .milliseconds(50),
            totalScanTimeout: .seconds(2),
            sizer: slowSizer,
            busyGuard: BusyProcessGuard(provider: MockRunningProcessProvider(names: [])),
            whitelistStore: whitelist
        )

        let candidates = try await perTargetScanner.scan()
        let byCategory = Dictionary(uniqueKeysWithValues: candidates.map { ($0.category, $0) })

        XCTAssertEqual(byCategory[.xcodeDerivedData]?.status, .timedOut)
        XCTAssertEqual(byCategory[.xcodeDerivedData]?.isSelected, false)
        XCTAssertEqual(byCategory[.homebrewCache]?.status, .ready)
        XCTAssertEqual(byCategory[.homebrewCache]?.sizeBytes, 256)
        XCTAssertGreaterThanOrEqual(slowSizer.cancellationObservedCount, 1)

        // Total-scan timeout: stops all slow targets within ~70ms.
        let allSlowSizer = SlowDirectorySizer(slowPathSubstring: "Library", delay: .seconds(5))
        let totalBudgetScanner = DevCacheScanner(
            homeDirectory: home,
            targets: [
                DevCacheTarget(category: .xcodeDerivedData, relativePath: "Library/Developer/Xcode/DerivedData"),
                DevCacheTarget(category: .homebrewCache, relativePath: "Library/Caches/Homebrew")
            ],
            perTargetTimeout: .seconds(4),
            totalScanTimeout: .milliseconds(60),
            sizer: allSlowSizer,
            busyGuard: BusyProcessGuard(provider: MockRunningProcessProvider(names: [])),
            whitelistStore: whitelist
        )

        let clock = ContinuousClock()
        let start = clock.now
        let timedOutCandidates = try await totalBudgetScanner.scan()
        let elapsed = start.duration(to: clock.now)

        XCTAssertLessThan(elapsed, .seconds(1))
        XCTAssertTrue(timedOutCandidates.allSatisfy { $0.status == .timedOut && !$0.isSelected })

        // Explicit Task cancellation propagates cleanly.
        let cancellableTask = Task {
            try await totalBudgetScanner.scan()
        }
        try await Task.sleep(for: .milliseconds(20))
        cancellableTask.cancel()
        do {
            _ = try await cancellableTask.value
            XCTFail("Expected CancellationError when caller cancels scan task")
        } catch is CancellationError {
            // Expected
        }
    }

    // MARK: - 7. Audit Log Cap (100 Entries) & Export

    func testAuditLogStoreCapsAt100EntriesAndExportsJSON() throws {
        let (tempRoot, _) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let logURL = tempRoot.appendingPathComponent("audit-log.json")
        let store = CleanerAuditLogStore(fileURL: logURL)

        for index in 1...115 {
            try store.append(
                CleanerAuditEntry(
                    action: "Action \(index)",
                    freedBytes: UInt64(index * 10),
                    itemCount: index,
                    routedToTrash: true
                )
            )
        }

        let loaded = store.loadEntries()
        XCTAssertEqual(loaded.count, 100)
        XCTAssertEqual(loaded.first?.action, "Action 115")
        XCTAssertEqual(loaded.last?.action, "Action 16")

        let exportedData = try store.exportJSON()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([CleanerAuditEntry].self, from: exportedData)
        XCTAssertEqual(decoded.count, 100)
    }

    // MARK: - 8. Zero Background Scan When Hidden, Suspension Resume & Trash Ordering

    func testStoreZeroBackgroundScanWhenHiddenAndMoCLIDetection() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let brewFile = home.appendingPathComponent("Library/Caches/Homebrew/bottle.tar.gz")
        let trashFile = home.appendingPathComponent(".Trash/discarded.txt")
        try writeExactBytes(300, to: brewFile)
        try writeExactBytes(90, to: trashFile)

        let spySizer = SlowDirectorySizer(slowPathSubstring: nil, delay: .zero)
        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )
        let trashRouter = RecordingTrashRouter(mockTrashDirectory: tempRoot.appendingPathComponent("MockTrash"))
        let trashEmptier = RecordingTrashEmptier()

        let devScanner = DevCacheScanner(
            homeDirectory: home,
            sizer: spySizer,
            busyGuard: BusyProcessGuard(provider: MockRunningProcessProvider(names: [])),
            whitelistStore: whitelist,
            trashRouter: trashRouter,
            trashEmptier: trashEmptier
        )

        let suiteName = "SmartCleanerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let auditStore = CleanerAuditLogStore(fileURL: tempRoot.appendingPathComponent("audit.json"))
        let store = SmartCleanerStore(
            homeDirectory: home,
            devCacheScanner: devScanner,
            appResidualScanner: AppResidualScanner(
                homeDirectory: home,
                installedAppProvider: StaticInstalledAppProvider(apps: []),
                whitelistStore: whitelist,
                trashRouter: trashRouter
            ),
            whitelistStore: whitelist,
            auditLogStore: auditStore,
            moCLIDetector: MockMoCLIDetector(path: "/opt/homebrew/bin/mo"),
            defaults: defaults,
            categoriesDefaultsKey: "test.categories"
        )

        // Zero scans on init or while hidden / unselected.
        XCTAssertEqual(spySizer.measureCallCount, 0)
        XCTAssertEqual(store.moCLIPath, "/opt/homebrew/bin/mo")

        store.setSurfaceActive(isVisible: false, isSelectedTab: true)
        store.setSurfaceActive(isVisible: true, isSelectedTab: false)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(spySizer.measureCallCount, 0)

        // If surface activates during a suspended transition, scan starts once suspension ends.
        store.setInteractionSuspended(true)
        store.setSurfaceActive(isVisible: true, isSelectedTab: true)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(spySizer.measureCallCount, 0)

        store.setInteractionSuspended(false)
        for _ in 0..<40 where store.devCacheCandidates.isEmpty || store.isScanningCaches {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(spySizer.measureCallCount, 0)
        XCTAssertEqual(
            store.devCacheCandidates.first(where: { $0.category == .homebrewCache })?.sizeBytes,
            300
        )

        // Rapid rescan cancellation: generation guard ensures `isScanningCaches` stays accurate.
        store.scheduleDevCacheScan()
        store.scheduleDevCacheScan()
        for _ in 0..<40 where store.isScanningCaches {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(store.isScanningCaches)

        // Execute Dry-Run preview -> confirmation -> Trash routing -> audit entry -> post-clean refresh.
        XCTAssertTrue(store.prepareCacheCleanPreview())
        XCTAssertEqual(store.dryRunPreview?.selectedBytes, 300)
        await store.confirmCacheClean()

        XCTAssertFalse(FileManager.default.fileExists(atPath: brewFile.path))
        XCTAssertEqual(trashRouter.trashedURLs.count, 1)
        XCTAssertTrue(trashEmptier.removedURLs.isEmpty)
        XCTAssertEqual(store.auditEntries.first?.routedToTrash, true)
        XCTAssertEqual(store.auditEntries.first?.freedBytes, 300)
        XCTAssertEqual(
            store.devCacheCandidates.first(where: { $0.category == .homebrewCache })?.sizeBytes,
            0
        )
        XCTAssertEqual(store.diskStatus?.trashBytes, 90)

        // Category toggle persists across store recreation.
        store.setCategory(.userTrash, enabled: false)
        XCTAssertFalse(store.enabledCategories.contains(.userTrash))
        let reloadedStore = SmartCleanerStore(
            homeDirectory: home,
            whitelistStore: whitelist,
            auditLogStore: auditStore,
            moCLIDetector: MockMoCLIDetector(path: nil),
            defaults: defaults,
            categoriesDefaultsKey: "test.categories"
        )
        XCTAssertFalse(reloadedStore.enabledCategories.contains(.userTrash))
        XCTAssertNil(reloadedStore.moCLIPath)
    }

    func testCleanProcessesUserTrashBeforeMovingDevCachesToTrash() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let brewDir = home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
        let brewFile = brewDir.appendingPathComponent("bottle.tar.gz")
        let trashDir = home.appendingPathComponent(".Trash", isDirectory: true)
        let oldTrashFile = trashDir.appendingPathComponent("old-junk.txt")

        try writeExactBytes(300, to: brewFile)
        try writeExactBytes(90, to: oldTrashFile)

        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )
        // Route dev caches directly into test `home/.Trash` to verify ordering:
        // `.userTrash` must empty pre-existing `old-junk.txt` BEFORE Homebrew moves into `.Trash`.
        let realStyleTrashRouter = RecordingTrashRouter(mockTrashDirectory: trashDir)
        let trashEmptier = RecordingTrashEmptier()

        let scanner = DevCacheScanner(
            homeDirectory: home,
            busyGuard: BusyProcessGuard(provider: MockRunningProcessProvider(names: [])),
            whitelistStore: whitelist,
            trashRouter: realStyleTrashRouter,
            trashEmptier: trashEmptier
        )

        let candidates = try await scanner.scan().map { candidate -> CleanCandidate in
            var copy = candidate
            if copy.category == .homebrewCache || copy.category == .userTrash {
                copy.isSelected = true
            } else {
                copy.isSelected = false
            }
            return copy
        }

        let report = try await scanner.clean(candidates: candidates)
        XCTAssertEqual(report.userTrashEmptyResult?.freedBytes, 90)
        XCTAssertEqual(report.userTrashEmptyResult?.routedToTrash, false)
        XCTAssertEqual(report.cacheCleanResult?.freedBytes, 300)
        XCTAssertEqual(report.cacheCleanResult?.routedToTrash, true)

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldTrashFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: brewFile.path))

        // Freshly trashed Homebrew artifact MUST remain recoverable inside `home/.Trash`.
        let remainingTrashItems = try FileManager.default.contentsOfDirectory(
            at: trashDir,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(remainingTrashItems.count, 1)
        XCTAssertTrue(remainingTrashItems[0].lastPathComponent.hasSuffix("bottle.tar.gz"))
    }

    func testCompactWidgetVisibilityLifecycleAndCompactByteFormatting() async throws {
        XCTAssertEqual(CleanerFormatting.formatCompactBytes(0), "0 KB")
        XCTAssertEqual(CleanerFormatting.formatCompactBytes(5_200_000), "5.2 MB")
        XCTAssertEqual(CleanerFormatting.formatCompactBytes(24_000_000), "24 MB")
        XCTAssertEqual(CleanerFormatting.formatCompactBytes(2_400_000_000), "2.4 GB")
        XCTAssertEqual(CleanerFormatting.formatCompactBytes(128_000_000_000), "128 GB")

        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try writeExactBytes(1_500, to: home.appendingPathComponent("Library/Caches/Homebrew/bottle.tar.gz"))
        try writeExactBytes(500, to: home.appendingPathComponent(".Trash/old.dat"))

        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )
        let spySizer = SlowDirectorySizer(slowPathSubstring: nil, delay: .zero)
        let trashRouter = RecordingTrashRouter(mockTrashDirectory: tempRoot.appendingPathComponent("MockTrash"))
        let devScanner = DevCacheScanner(
            homeDirectory: home,
            sizer: spySizer,
            busyGuard: BusyProcessGuard(provider: MockRunningProcessProvider(names: [])),
            whitelistStore: whitelist,
            trashRouter: trashRouter,
            trashEmptier: RecordingTrashEmptier()
        )

        let suiteName = "SmartCleanerTests.Compact.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SmartCleanerStore(
            homeDirectory: home,
            devCacheScanner: devScanner,
            appResidualScanner: AppResidualScanner(
                homeDirectory: home,
                installedAppProvider: StaticInstalledAppProvider(apps: []),
                whitelistStore: whitelist,
                trashRouter: trashRouter
            ),
            whitelistStore: whitelist,
            auditLogStore: CleanerAuditLogStore(fileURL: tempRoot.appendingPathComponent("audit.json")),
            moCLIDetector: MockMoCLIDetector(path: nil),
            defaults: defaults,
            categoriesDefaultsKey: "test.compact.categories"
        )

        XCTAssertFalse(store.isCompactWidgetVisible)
        XCTAssertFalse(store.isCompactTimerRunning)
        XCTAssertNil(store.lastCacheScanAt)
        XCTAssertEqual(spySizer.measureCallCount, 0)

        store.setCompactWidgetVisible(true)
        XCTAssertTrue(store.isCompactWidgetVisible)
        XCTAssertTrue(store.isCompactTimerRunning)

        for _ in 0..<40 where store.lastCacheScanAt == nil || store.isScanningCaches {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNotNil(store.lastCacheScanAt)
        XCTAssertEqual(store.totalJunkBytes, 2_000)
        let firstScanCount = spySizer.measureCallCount
        XCTAssertGreaterThan(firstScanCount, 0)

        // Hide and re-show within 60s reuses the cached scan without re-scanning immediately.
        store.setCompactWidgetVisible(false)
        XCTAssertFalse(store.isCompactWidgetVisible)
        XCTAssertFalse(store.isCompactTimerRunning)

        store.setCompactWidgetVisible(true)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(spySizer.measureCallCount, firstScanCount)
        XCTAssertTrue(store.isCompactTimerRunning)

        // Interaction suspension tears down compact timer cleanly.
        store.setInteractionSuspended(true)
        XCTAssertFalse(store.isCompactTimerRunning)

        store.setInteractionSuspended(false)
        XCTAssertTrue(store.isCompactTimerRunning)

        store.setCompactWidgetVisible(false)
        XCTAssertFalse(store.isCompactTimerRunning)
    }

    func testWhitelistBlocksDifferentCasePathAndSymlinkAppIsRejected() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let mixedCaseTarget = home.appendingPathComponent("Library/Caches/MixedCaseFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: mixedCaseTarget, withIntermediateDirectories: true)
        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )
        let saved = try whitelist.addPath(mixedCaseTarget.path)
        let lowerVariant = URL(fileURLWithPath: mixedCaseTarget.path.lowercased())
        XCTAssertThrowsError(try whitelist.assertSafeToOperate(on: lowerVariant, userWhitelist: saved)) { error in
            guard case .protectedWhitelistedPath = (error as? CleanerWhitelistError) else {
                XCTFail("Expected case-insensitive whitelist rejection, got \(error)")
                return
            }
        }

        let realApp = try makeSampleApp(
            at: tempRoot.appendingPathComponent("RealApp.app", isDirectory: true),
            bundleID: "com.example.realapp",
            name: "RealApp"
        )
        let linkApp = tempRoot.appendingPathComponent("LinkApp.app", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkApp, withDestinationURL: realApp)
        let scanner = AppResidualScanner(homeDirectory: home, whitelistStore: whitelist)
        do {
            _ = try await scanner.analyze(appURL: linkApp)
            XCTFail("Expected AppResidualScannerError.invalidAppBundle for symlinked .app")
        } catch AppResidualScannerError.invalidAppBundle {
            // Expected fail-closed rejection of symlinked .app bundle.
        }
    }

    func testSetSurfaceActiveDefersSyncCLIProbeAndReusesFreshCacheOnTabRevisit() async throws {
        let (tempRoot, home) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try writeExactBytes(2_048, to: home.appendingPathComponent("Library/Caches/Homebrew/bottle.tar.gz"))

        let whitelist = CleanerWhitelistStore(
            fileURL: tempRoot.appendingPathComponent("whitelist.json"),
            homeDirectory: home
        )
        let spySizer = SlowDirectorySizer(slowPathSubstring: nil, delay: .zero)
        let cliSpy = CountingMoCLIDetector(path: "/opt/homebrew/bin/mo")
        let trashRouter = RecordingTrashRouter(mockTrashDirectory: tempRoot.appendingPathComponent("MockTrash"))
        let devScanner = DevCacheScanner(
            homeDirectory: home,
            sizer: spySizer,
            busyGuard: BusyProcessGuard(provider: MockRunningProcessProvider(names: [])),
            whitelistStore: whitelist,
            trashRouter: trashRouter,
            trashEmptier: RecordingTrashEmptier()
        )
        let suiteName = "SmartCleanerTests.TabSettle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SmartCleanerStore(
            homeDirectory: home,
            devCacheScanner: devScanner,
            appResidualScanner: AppResidualScanner(
                homeDirectory: home,
                installedAppProvider: StaticInstalledAppProvider(apps: []),
                whitelistStore: whitelist,
                trashRouter: trashRouter
            ),
            whitelistStore: whitelist,
            auditLogStore: CleanerAuditLogStore(fileURL: tempRoot.appendingPathComponent("audit.json")),
            moCLIDetector: cliSpy,
            defaults: defaults,
            categoriesDefaultsKey: "test.tabsettle.categories",
            transitionSettleDelay: .milliseconds(80)
        )
        let cliCallsAfterInit = cliSpy.callCount

        store.setSurfaceActive(isVisible: true, isSelectedTab: true)
        XCTAssertEqual(spySizer.measureCallCount, 0, "Tab switch tick must defer filesystem scan past settle window")
        XCTAssertEqual(cliSpy.callCount, cliCallsAfterInit, "Tab switch tick must not call detectInstalledCLIPath() synchronously on @MainActor")

        for _ in 0..<40 where store.lastCacheScanAt == nil || store.isScanningCaches {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotNil(store.lastCacheScanAt)
        let firstScanCount = spySizer.measureCallCount
        XCTAssertGreaterThan(firstScanCount, 0)
        XCTAssertGreaterThan(cliSpy.callCount, cliCallsAfterInit)

        store.setSurfaceActive(isVisible: false, isSelectedTab: false)
        store.setSurfaceActive(isVisible: true, isSelectedTab: true)
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(spySizer.measureCallCount, firstScanCount, "Re-selecting SmartCleaner within 60s with unchanged roots should reuse fresh scan results")
        store.stopAllScans()
    }

    // MARK: - Helpers

    private func makeTempWorkspace() throws -> (root: URL, home: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SmartCleanerTests-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("Home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return (root, home)
    }

    private func writeExactBytes(_ count: Int, to fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = Data(repeating: 0x41, count: count)
        try data.write(to: fileURL)
    }

    private func makeSampleApp(
        at appURL: URL,
        bundleID: String,
        name: String
    ) throws -> URL {
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": name,
            "CFBundleDisplayName": name,
            "CFBundleExecutable": name
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))
        return appURL
    }
}

// MARK: - Test Doubles

private struct MockRunningProcessProvider: RunningProcessProviding {
    let names: Set<String>

    func runningProcessNames() async -> Set<String> {
        names
    }
}

private final class MutableMockRunningProcessProvider: RunningProcessProviding {
    private let state: OSAllocatedUnfairLock<Set<String>>

    init(names: Set<String>) {
        self.state = OSAllocatedUnfairLock(initialState: names)
    }

    func setNames(_ names: Set<String>) {
        state.withLock { $0 = names }
    }

    func runningProcessNames() async -> Set<String> {
        state.withLock { $0 }
    }
}

private final class RecordingTrashRouter: TrashRouting {
    private let mockTrashDirectory: URL
    private let state = OSAllocatedUnfairLock<[URL]>(initialState: [])

    init(mockTrashDirectory: URL) {
        self.mockTrashDirectory = mockTrashDirectory
    }

    var trashedURLs: [URL] {
        state.withLock { $0 }
    }

    @discardableResult
    func trashItem(at url: URL) throws -> URL? {
        let fm = FileManager.default
        try fm.createDirectory(at: mockTrashDirectory, withIntermediateDirectories: true)
        let destination = mockTrashDirectory
            .appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try fm.moveItem(at: url, to: destination)
        state.withLock { $0.append(url) }
        return destination
    }
}

private final class RecordingTrashEmptier: UserTrashEmptying {
    private let state = OSAllocatedUnfairLock<[URL]>(initialState: [])

    var removedURLs: [URL] {
        state.withLock { $0 }
    }

    func removeUserTrashItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
        state.withLock { $0.append(url) }
    }
}

private final class SlowDirectorySizer: DirectorySizing {
    private let slowPathSubstring: String?
    private let delay: Duration
    private let delegate = FileSystemDirectorySizer()
    private let callCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)
    private let cancelledLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    init(slowPathSubstring: String?, delay: Duration) {
        self.slowPathSubstring = slowPathSubstring
        self.delay = delay
    }

    var measureCallCount: Int {
        callCountLock.withLock { $0 }
    }

    var cancellationObservedCount: Int {
        cancelledLock.withLock { $0 }
    }

    func measure(url: URL) async throws -> DirectorySizeResult {
        callCountLock.withLock { $0 += 1 }
        if let slowPathSubstring, url.path.contains(slowPathSubstring), delay > .zero {
            do {
                try await Task.sleep(for: delay)
            } catch is CancellationError {
                cancelledLock.withLock { $0 += 1 }
                throw CancellationError()
            }
        }
        return try await delegate.measure(url: url)
    }
}

private struct StaticInstalledAppProvider: InstalledAppProviding {
    let apps: [InstalledAppInfo]

    func installedApps() -> [InstalledAppInfo] {
        apps
    }
}

private struct MockMoCLIDetector: MoCLIDetecting {
    let path: String?

    func detectInstalledCLIPath() -> String? {
        path
    }
}

private final class CountingMoCLIDetector: MoCLIDetecting, @unchecked Sendable {
    private let path: String?
    private let countLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    init(path: String?) {
        self.path = path
    }

    var callCount: Int {
        countLock.withLock { $0 }
    }

    func detectInstalledCLIPath() -> String? {
        countLock.withLock { $0 += 1 }
        return path
    }
}
