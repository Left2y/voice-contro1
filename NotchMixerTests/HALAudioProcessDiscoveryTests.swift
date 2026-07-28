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
}
