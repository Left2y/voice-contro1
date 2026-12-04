import Foundation

enum PluginEvent: Equatable, Sendable {
    case aiActiveSessionCountChanged(Int)
    case aiWaitingForApprovalChanged(Bool)
    case audioDuckRequested(duration: TimeInterval)
    case keepAwakeStateChanged(isActive: Bool, reason: String?)
    case microphoneMuteChanged(Bool)
}

@MainActor
final class PluginEventSubscription {
    fileprivate let id: UUID
    private weak var bus: PluginEventBus?
    private(set) var isCancelled = false

    fileprivate init(id: UUID, bus: PluginEventBus) {
        self.id = id
        self.bus = bus
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        bus?.removeSubscription(id: id)
        bus = nil
    }
}

@MainActor
final class PluginEventBus {
    private struct Entry {
        weak var token: PluginEventSubscription?
        let handler: @MainActor (PluginEvent) -> Void
    }

    private var entries: [UUID: Entry] = [:]
    private(set) var lastPublishedEvent: PluginEvent?

    init() {}

    var activeSubscriberCount: Int {
        entries.values.count { $0.token?.isCancelled == false }
    }

    func subscribe(_ handler: @escaping @MainActor (PluginEvent) -> Void) -> PluginEventSubscription {
        let id = UUID()
        let subscription = PluginEventSubscription(id: id, bus: self)
        entries[id] = Entry(token: subscription, handler: handler)
        return subscription
    }

    func publish(_ event: PluginEvent) {
        lastPublishedEvent = event
        var staleIDs: [UUID] = []
        var handlers: [@MainActor (PluginEvent) -> Void] = []
        handlers.reserveCapacity(entries.count)
        for (id, entry) in entries {
            if let token = entry.token, !token.isCancelled {
                handlers.append(entry.handler)
            } else {
                staleIDs.append(id)
            }
        }
        for id in staleIDs { entries.removeValue(forKey: id) }
        for handler in handlers { handler(event) }
    }

    func removeAllSubscribers() {
        let tokens = entries.values.compactMap(\.token)
        entries.removeAll()
        tokens.forEach { $0.cancel() }
    }

    fileprivate func removeSubscription(id: UUID) {
        entries.removeValue(forKey: id)
    }
}
