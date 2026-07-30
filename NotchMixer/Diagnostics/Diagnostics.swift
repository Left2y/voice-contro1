import OSLog

enum Diagnostics {
    static let discovery = Logger(subsystem: "com.cyleft.NotchMixer", category: "ProcessDiscovery")
    static let engine = Logger(subsystem: "com.cyleft.NotchMixer", category: "AudioEngine")
    static let recovery = Logger(subsystem: "com.cyleft.NotchMixer", category: "Recovery")
    static let interaction = Logger(
        subsystem: "com.cyleft.NotchMixer",
        category: "Interaction"
    )
}

enum MixerPerformanceTrace {
    private static let log = OSLog(
        subsystem: "com.cyleft.NotchMixer",
        category: .pointsOfInterest
    )

    static func primaryMouseDown(surface: StaticString) {
        os_signpost(
            .event,
            log: log,
            name: "PrimaryMouseDown",
            "%{public}s",
            String(describing: surface)
        )
    }

    static func beginSurfaceTransition(
        from: NotchIslandPresentation.Mode,
        to: NotchIslandPresentation.Mode
    ) -> OSSignpostID {
        let identifier = OSSignpostID(log: log)
        os_signpost(
            .begin,
            log: log,
            name: "SurfaceTransition",
            signpostID: identifier,
            "from=%{public}s to=%{public}s",
            String(describing: from),
            String(describing: to)
        )
        return identifier
    }

    static func endSurfaceTransition(
        _ identifier: OSSignpostID,
        completed: Bool
    ) {
        os_signpost(
            .end,
            log: log,
            name: "SurfaceTransition",
            signpostID: identifier,
            "completed=%{public}s",
            completed ? "true" : "false"
        )
    }

    static func nativeControlTracking(
        channelID: String,
        isTracking: Bool
    ) {
        os_signpost(
            .event,
            log: log,
            name: "NativeControlTracking",
            "channel=%{public}s state=%{public}s",
            channelID,
            isTracking ? "begin" : "end"
        )
    }

    static func nativeMenuTracking(isTracking: Bool) {
        os_signpost(
            .event,
            log: log,
            name: "NativeMenuTracking",
            "state=%{public}s",
            isTracking ? "begin" : "end"
        )
    }

    static func beginVisualMeterBatch(
        kind: String,
        channelCount: Int
    ) -> OSSignpostID {
        let identifier = OSSignpostID(log: log)
        os_signpost(
            .begin,
            log: log,
            name: "VisualMeterBatch",
            signpostID: identifier,
            "kind=%{public}s channels=%{public}d",
            kind,
            channelCount
        )
        return identifier
    }

    static func endVisualMeterBatch(
        _ identifier: OSSignpostID,
        completed: Bool
    ) {
        os_signpost(
            .end,
            log: log,
            name: "VisualMeterBatch",
            signpostID: identifier,
            "completed=%{public}s",
            completed ? "true" : "false"
        )
    }
}
