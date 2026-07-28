import AppKit
import CoreAudio
import Darwin
import Foundation

struct HALAudioProcessDiscovery: AudioProcessDiscovering {
    private let applicationResolver: AudioProcessApplicationResolver

    init(applicationResolver: AudioProcessApplicationResolver = AudioProcessApplicationResolver()) {
        self.applicationResolver = applicationResolver
    }

    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        try CoreAudioPropertyReader.processObjectIDs().compactMap(makeSnapshot)
    }

    private func makeSnapshot(objectID: AudioObjectID) -> AudioProcessSnapshot? {
        guard let processID: pid_t = try? CoreAudioPropertyReader.value(
            objectID: objectID,
            selector: kAudioProcessPropertyPID,
            initialValue: pid_t(0)
        ), processID > 0, processID != getpid() else {
            return nil
        }

        let bundleID = normalizedBundleID(
            try? CoreAudioPropertyReader.ownedString(
                objectID: objectID,
                selector: kAudioProcessPropertyBundleID
            )
        )
        let runningValue: UInt32 = (try? CoreAudioPropertyReader.value(
            objectID: objectID,
            selector: kAudioProcessPropertyIsRunningOutput,
            initialValue: UInt32(0)
        )) ?? 0

        let application = applicationResolver.resolve(
            processID: processID,
            audioBundleID: bundleID
        )

        return AudioProcessSnapshot(
            objectID: objectID,
            processID: processID,
            bundleID: application.bundleID,
            displayName: application.displayName,
            isRunningOutput: runningValue != 0
        )
    }

    private func normalizedBundleID(_ bundleID: String?) -> String? {
        guard let value = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}

struct AudioProcessApplicationIdentity: Equatable {
    let bundleID: String?
    let displayName: String
}

struct AudioProcessApplicationResolver {
    typealias ApplicationLookup = (pid_t) -> AudioProcessApplicationIdentity?
    typealias ParentProcessLookup = (pid_t) -> pid_t?
    typealias RegisteredApplicationLookup = (String) -> AudioProcessApplicationIdentity?
    typealias DecoratedHostLookup = (String) -> AudioProcessApplicationIdentity?

    private let applicationLookup: ApplicationLookup
    private let parentProcessLookup: ParentProcessLookup
    private let registeredApplicationLookup: RegisteredApplicationLookup
    private let decoratedHostLookup: DecoratedHostLookup

    init(
        applicationLookup: @escaping ApplicationLookup = Self.runningApplication,
        parentProcessLookup: @escaping ParentProcessLookup = Self.parentProcessID,
        registeredApplicationLookup: @escaping RegisteredApplicationLookup = Self.registeredApplication,
        decoratedHostLookup: @escaping DecoratedHostLookup = Self.runningApplication(named:)
    ) {
        self.applicationLookup = applicationLookup
        self.parentProcessLookup = parentProcessLookup
        self.registeredApplicationLookup = registeredApplicationLookup
        self.decoratedHostLookup = decoratedHostLookup
    }

    func resolve(processID: pid_t, audioBundleID: String?) -> AudioProcessApplicationIdentity {
        let processApplication = applicationLookup(processID)
        let helperIdentity = Self.isLikelyHelper(
            bundleID: audioBundleID ?? processApplication?.bundleID,
            displayName: processApplication?.displayName
        )

        if helperIdentity, let hostApplication = hostApplication(startingAt: processID) {
            return hostApplication
        }
        if helperIdentity,
           let displayName = processApplication?.displayName,
           let hostName = Self.hostName(fromDecoratedHelperName: displayName),
           let hostApplication = decoratedHostLookup(hostName) {
            return hostApplication
        }

        if
            let audioBundleID,
            !Self.isLikelyHelper(bundleID: audioBundleID, displayName: nil),
            let registeredApplication = registeredApplicationLookup(audioBundleID)
        {
            return registeredApplication
        }

        if let processApplication {
            return processApplication
        }

        return AudioProcessApplicationIdentity(
            bundleID: audioBundleID,
            displayName: audioBundleID?.split(separator: ".").last.map(String.init)
                ?? "PID \(processID)"
        )
    }

    static func isLikelyHelper(bundleID: String?, displayName: String?) -> Bool {
        let normalizedBundleID = bundleID?.lowercased() ?? ""
        let bundleComponents = normalizedBundleID.split(separator: ".")
        if bundleComponents.last == "helper"
            || normalizedBundleID.contains(".helper.")
            || normalizedBundleID.hasPrefix("com.apple.webkit.") {
            return true
        }

        let normalizedName = displayName?.lowercased() ?? ""
        return normalizedName == "helper"
            || normalizedName.hasSuffix(" helper")
            || normalizedName.contains(" helper (")
            || normalizedName.hasSuffix(" graphics and media")
            || normalizedName.hasSuffix(" networking")
            || normalizedName.hasSuffix(" web content")
    }

    static func hostName(fromDecoratedHelperName displayName: String) -> String? {
        let suffixes = [
            " Graphics and Media",
            " Networking",
            " Web Content"
        ]
        for suffix in suffixes where displayName.hasSuffix(suffix) {
            let name = String(displayName.dropLast(suffix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
        return nil
    }

    private func hostApplication(startingAt processID: pid_t) -> AudioProcessApplicationIdentity? {
        var visitedProcessIDs: Set<pid_t> = [processID]
        var currentProcessID = processID

        for _ in 0..<8 {
            guard
                let parentProcessID = parentProcessLookup(currentProcessID),
                parentProcessID > 1,
                visitedProcessIDs.insert(parentProcessID).inserted
            else {
                return nil
            }

            if
                let application = applicationLookup(parentProcessID),
                !Self.isLikelyHelper(
                    bundleID: application.bundleID,
                    displayName: application.displayName
                )
            {
                return application
            }
            currentProcessID = parentProcessID
        }

        return nil
    }

    private static func runningApplication(processID: pid_t) -> AudioProcessApplicationIdentity? {
        guard let application = NSRunningApplication(processIdentifier: processID) else {
            return nil
        }
        let bundleID = application.bundleIdentifier
        let displayName = application.localizedName
            ?? bundleID?.split(separator: ".").last.map(String.init)
        guard let displayName, !displayName.isEmpty else { return nil }
        return AudioProcessApplicationIdentity(bundleID: bundleID, displayName: displayName)
    }

    private static func parentProcessID(processID: pid_t) -> pid_t? {
        var processInfo = proc_bsdinfo()
        let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        let actualSize = withUnsafeMutablePointer(to: &processInfo) { pointer in
            proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, pointer, expectedSize)
        }
        guard actualSize == expectedSize else { return nil }
        let parentProcessID = pid_t(processInfo.pbi_ppid)
        return parentProcessID > 0 ? parentProcessID : nil
    }

    private static func registeredApplication(bundleID: String) -> AudioProcessApplicationIdentity? {
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let bundle = Bundle(url: applicationURL)
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? FileManager.default.displayName(atPath: applicationURL.path)
        guard !displayName.isEmpty else { return nil }
        return AudioProcessApplicationIdentity(bundleID: bundleID, displayName: displayName)
    }

    private static func runningApplication(named displayName: String) -> AudioProcessApplicationIdentity? {
        NSWorkspace.shared.runningApplications.lazy
            .compactMap { application -> AudioProcessApplicationIdentity? in
                guard application.localizedName == displayName,
                      let bundleID = application.bundleIdentifier else {
                    return nil
                }
                return AudioProcessApplicationIdentity(
                    bundleID: bundleID,
                    displayName: displayName
                )
            }
            .first
    }
}
