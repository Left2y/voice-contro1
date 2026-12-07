import Foundation

@MainActor
final class SmartCleanerStore: ObservableObject {
    static let compactRefreshInterval: TimeInterval = 60.0, timerRunLoopMode: RunLoop.Mode = .default

    @Published private(set) var diskStatus: DiskSpaceStatus?
    @Published private(set) var devCacheCandidates: [CleanCandidate] = []
    @Published private(set) var dryRunPreview: DryRunPreview?
    @Published private(set) var appUninstallPlan: AppUninstallPlan?
    @Published var includeAppBundleInUninstall: Bool = true
    @Published private(set) var auditEntries: [CleanerAuditEntry] = []
    @Published private(set) var whitelistPaths: [String] = []
    @Published private(set) var whitelistCorruptedMessage: String?
    @Published private(set) var enabledCategories: Set<CleanCategory>
    @Published private(set) var isScanningCaches: Bool = false
    @Published private(set) var isCleaningCaches: Bool = false
    @Published private(set) var isAnalyzingApp: Bool = false
    @Published private(set) var isUninstallingApp: Bool = false
    @Published private(set) var moCLIPath: String?
    @Published private(set) var lastCacheScanAt: Date?
    @Published private(set) var lastStatusMessage: String?
    @Published private(set) var lastErrorMessage: String?

    private(set) var isSurfaceActive = false, isCompactWidgetVisible = false, isInteractionSuspended = false
    var totalJunkBytes: UInt64 { devCacheCandidates.filter { $0.existsOnDisk && $0.status.isReady }.reduce(into: UInt64(0)) { $0 &+= $1.sizeBytes } }
    var junkFillFraction: Double { totalJunkBytes == 0 ? 0 : min(max(Double(totalJunkBytes) / 10_000_000_000.0, 0.08), 1.0) }
    var isCompactTimerRunning: Bool { compactRefreshTimer?.isValid == true }
    var selectedCacheBytes: UInt64 { devCacheCandidates.filter { $0.isSelected && $0.status.isReady }.reduce(into: UInt64(0)) { $0 &+= $1.sizeBytes } }

    let homeDirectory: URL, whitelistStore: CleanerWhitelistStore
    private let devCacheScanner: DevCacheScanner, appResidualScanner: AppResidualScanner
    private let auditLogStore: CleanerAuditLogStore, moCLIDetector: any MoCLIDetecting
    private let defaults: UserDefaults, categoriesDefaultsKey: String
    private let transitionSettleDelay: Duration
    private var cacheScanTask, appAnalysisTask, compactStatusTask: Task<Void, Never>?, compactRefreshTimer: Timer?
    private var cacheScanGeneration: UInt64 = 0, appAnalysisGeneration: UInt64 = 0, needsScanOnResume = false, lastRootMtimes: [String: Date] = [:]

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, devCacheScanner: DevCacheScanner? = nil,
        appResidualScanner: AppResidualScanner? = nil, whitelistStore: CleanerWhitelistStore? = nil,
        auditLogStore: CleanerAuditLogStore = CleanerAuditLogStore(), moCLIDetector: (any MoCLIDetecting)? = nil,
        defaults: UserDefaults = .standard, categoriesDefaultsKey: String = "smartCleaner.enabledCategories.v1",
        transitionSettleDelay: Duration? = nil
    ) {
        let wl = whitelistStore ?? CleanerWhitelistStore(homeDirectory: homeDirectory)
        self.homeDirectory = homeDirectory; self.whitelistStore = wl
        self.devCacheScanner = devCacheScanner ?? DevCacheScanner(homeDirectory: homeDirectory, whitelistStore: wl)
        self.appResidualScanner = appResidualScanner ?? AppResidualScanner(homeDirectory: homeDirectory, whitelistStore: wl)
        self.auditLogStore = auditLogStore; self.moCLIDetector = moCLIDetector ?? SystemMoCLIDetector(homeDirectory: homeDirectory)
        self.defaults = defaults; self.categoriesDefaultsKey = categoriesDefaultsKey
        let isTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.transitionSettleDelay = transitionSettleDelay ?? (isTest ? .zero : .milliseconds(260))
        self.enabledCategories = defaults.stringArray(forKey: categoriesDefaultsKey).map { Set($0.compactMap(CleanCategory.init(rawValue:)).filter(\.isDevCache)) } ?? Set(CleanCategory.devCacheCategories)
        reloadWhitelistState(); auditEntries = auditLogStore.loadEntries(); moCLIPath = self.moCLIDetector.detectInstalledCLIPath()
    }

    func setSurfaceActive(isVisible: Bool, isSelectedTab: Bool) {
        let active = isVisible && isSelectedTab; guard active != isSurfaceActive else { return }; isSurfaceActive = active
        guard active else { if !isCompactWidgetVisible { needsScanOnResume = false; stopAllScans() }; return }
        if isInteractionSuspended {
            needsScanOnResume = true
        } else {
            needsScanOnResume = false
            scheduleDevCacheScan(afterSettle: transitionSettleDelay > .zero, skipIfFresh: true)
        }
    }

    func setCompactWidgetVisible(_ visible: Bool) {
        guard visible != isCompactWidgetVisible else { return }; isCompactWidgetVisible = visible; reconcileCompactTimer()
        if visible {
            refreshEnvironmentStatusAsync()
            let needsFresh = lastCacheScanAt.map { Date().timeIntervalSince($0) >= Self.compactRefreshInterval } ?? true
            if isInteractionSuspended { if needsFresh { needsScanOnResume = true } }
            else if needsFresh { scheduleDevCacheScan(afterSettle: false, skipIfFresh: false) }
        } else if !isSurfaceActive { needsScanOnResume = false; stopAllScans() }
    }

    func setInteractionSuspended(_ isSuspended: Bool) {
        guard isSuspended != isInteractionSuspended else { return }; isInteractionSuspended = isSuspended; reconcileCompactTimer()
        if isSuspended {
            if (isSurfaceActive || isCompactWidgetVisible) && (isScanningCaches || devCacheCandidates.isEmpty) { needsScanOnResume = true }
            stopAllScans()
        } else if (isSurfaceActive || isCompactWidgetVisible) && (needsScanOnResume || devCacheCandidates.isEmpty) {
            needsScanOnResume = false; scheduleDevCacheScan(afterSettle: false, skipIfFresh: !devCacheCandidates.isEmpty)
        }
    }

    func stopAllScans() {
        cacheScanGeneration &+= 1; appAnalysisGeneration &+= 1
        cacheScanTask?.cancel(); cacheScanTask = nil; appAnalysisTask?.cancel(); appAnalysisTask = nil
        compactStatusTask?.cancel(); compactStatusTask = nil
        isScanningCaches = false; isAnalyzingApp = false
        if !isCompactWidgetVisible || isInteractionSuspended { compactRefreshTimer?.invalidate(); compactRefreshTimer = nil }
    }

    func scheduleDevCacheScan() {
        scheduleDevCacheScan(afterSettle: false, skipIfFresh: false)
    }

    func scheduleDevCacheScan(afterSettle: Bool, skipIfFresh: Bool) {
        guard (isSurfaceActive || isCompactWidgetVisible), !isInteractionSuspended else {
            if (isSurfaceActive || isCompactWidgetVisible) && isInteractionSuspended { needsScanOnResume = true }; return
        }
        needsScanOnResume = false; cacheScanTask?.cancel()
        let settleDelay = afterSettle ? transitionSettleDelay : .zero
        cacheScanTask = Task { [weak self] in
            if settleDelay > .zero { try? await Task.sleep(for: settleDelay) }
            guard !Task.isCancelled, let self, (self.isSurfaceActive || self.isCompactWidgetVisible), !self.isInteractionSuspended else { return }
            if skipIfFresh, !self.devCacheCandidates.isEmpty, let last = self.lastCacheScanAt, Date().timeIntervalSince(last) < 60.0 {
                let targets = self.devCacheScanner.targets, cats = self.enabledCategories, home = self.homeDirectory
                let wlStore = self.whitelistStore, detector = self.moCLIDetector
                let prevMtimes = self.lastRootMtimes
                let trashStats: (UInt64, Int) = {
                    let t = self.devCacheCandidates.first { $0.category == .userTrash }
                    return (t?.sizeBytes ?? 0, t?.itemCount ?? 0)
                }()
                let env = await Task.detached(priority: .utility) { () -> (WhitelistLoadState, String?, [String: Date], (UInt64, UInt64)) in
                    let wl = wlStore.loadState()
                    let cli = detector.detectInstalledCLIPath()
                    let mtimes = Self.snapshotRootMtimes(targets: targets, enabledCategories: cats, homeDirectory: home)
                    let caps = Self.measureDiskCapacities(homeDirectory: home)
                    return (wl, cli, mtimes, caps)
                }.value
                guard !Task.isCancelled, !self.isInteractionSuspended else { return }
                self.applyWhitelistState(env.0)
                if self.moCLIPath != env.1 { self.moCLIPath = env.1 }
                self.applyDiskCapacities(total: env.3.0, available: env.3.1, trashBytes: trashStats.0, trashItemCount: trashStats.1)
                if env.2 == prevMtimes { return }
            }
            await self.refreshDevCacheDryRun()
        }
    }

    private func reconcileCompactTimer() {
        guard isCompactWidgetVisible && !isInteractionSuspended else { compactRefreshTimer?.invalidate(); compactRefreshTimer = nil; return }
        guard compactRefreshTimer?.isValid != true else { return }
        let timer = Timer(timeInterval: Self.compactRefreshInterval, repeats: true) { [weak self] t in
            guard self != nil else { t.invalidate(); return }
            Task { @MainActor [weak self] in
                guard let self, self.isCompactWidgetVisible, !self.isInteractionSuspended else { return }
                let lastScan = self.lastCacheScanAt
                let prevMtimes = self.lastRootMtimes
                let targets = self.devCacheScanner.targets, cats = self.enabledCategories, home = self.homeDirectory
                let rootsChanged = await Task.detached(priority: .utility) {
                    Self.snapshotRootMtimes(targets: targets, enabledCategories: cats, homeDirectory: home) != prevMtimes
                }.value
                guard self.isCompactWidgetVisible, !self.isInteractionSuspended else { return }
                if let last = lastScan, Date().timeIntervalSince(last) < 300, !rootsChanged {
                    self.refreshEnvironmentStatusAsync()
                    return
                }
                self.scheduleDevCacheScan(afterSettle: false, skipIfFresh: false)
            }
        }
        timer.tolerance = 5.0; RunLoop.main.add(timer, forMode: Self.timerRunLoopMode); compactRefreshTimer = timer
    }

    nonisolated private static func snapshotRootMtimes(targets: [DevCacheTarget], enabledCategories: Set<CleanCategory>, homeDirectory: URL) -> [String: Date] {
        var map: [String: Date] = [:]
        for t in targets where enabledCategories.contains(t.category) {
            let u = t.resolveURL(homeDirectory: homeDirectory)
            if let mod = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate { map[u.path] = mod }
        }
        return map
    }

    nonisolated private static func measureDiskCapacities(homeDirectory: URL) -> (total: UInt64, available: UInt64) {
        let vals = try? homeDirectory.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let total = UInt64(max(0, vals?.volumeTotalCapacity ?? 0))
        let avail = UInt64(max(0, vals?.volumeAvailableCapacityForImportantUsage ?? vals?.volumeAvailableCapacity.map(Int64.init) ?? 0))
        return (total, avail)
    }

    func refreshDevCacheDryRun() async {
        guard !isCleaningCaches else { return }; cacheScanGeneration &+= 1; let gen = cacheScanGeneration
        isScanningCaches = true; lastErrorMessage = nil
        let wlStore = self.whitelistStore, detector = self.moCLIDetector
        let env = await Task.detached(priority: .utility) { (wlStore.loadState(), detector.detectInstalledCLIPath()) }.value
        guard !Task.isCancelled, cacheScanGeneration == gen else {
            if cacheScanGeneration == gen { isScanningCaches = false }
            return
        }
        applyWhitelistState(env.0)
        if moCLIPath != env.1 { moCLIPath = env.1 }
        defer { if cacheScanGeneration == gen { isScanningCaches = false } }
        do {
            let scanned = try await devCacheScanner.scan(enabledCategories: enabledCategories)
            guard !Task.isCancelled, cacheScanGeneration == gen else { return }
            let prev = Dictionary(devCacheCandidates.map { ($0.id, $0.isSelected) }, uniquingKeysWith: { _, latest in latest })
            let updatedCandidates = scanned.map { c in var u = c; if let p = prev[c.id], c.canToggleSelection { u.isSelected = p }; return u }
            let targets = devCacheScanner.targets, cats = enabledCategories, home = homeDirectory
            let postMeta = await Task.detached(priority: .utility) {
                (
                    mtimes: Self.snapshotRootMtimes(targets: targets, enabledCategories: cats, homeDirectory: home),
                    caps: Self.measureDiskCapacities(homeDirectory: home)
                )
            }.value
            guard !Task.isCancelled, cacheScanGeneration == gen else { return }
            devCacheCandidates = updatedCandidates
            lastCacheScanAt = Date()
            lastRootMtimes = postMeta.mtimes
            let trash = updatedCandidates.first { $0.category == .userTrash }
            applyDiskCapacities(total: postMeta.caps.total, available: postMeta.caps.available, trashBytes: trash?.sizeBytes ?? 0, trashItemCount: trash?.itemCount ?? 0)
        } catch is CancellationError { return } catch { if cacheScanGeneration == gen { lastErrorMessage = error.localizedDescription } }
    }

    func toggleCacheCandidate(id: String) {
        guard let i = devCacheCandidates.firstIndex(where: { $0.id == id }), devCacheCandidates[i].canToggleSelection else { return }
        devCacheCandidates[i].isSelected.toggle(); dryRunPreview = nil
    }
    func setAllCacheCandidatesSelected(_ isSelected: Bool) {
        for i in devCacheCandidates.indices { devCacheCandidates[i].isSelected = devCacheCandidates[i].canToggleSelection ? isSelected : false }; dryRunPreview = nil
    }

    @discardableResult
    func prepareCacheCleanPreview() -> Bool {
        lastErrorMessage = nil; reloadWhitelistState()
        if let msg = whitelistCorruptedMessage { lastErrorMessage = "安全熔断：\(msg)"; dryRunPreview = nil; return false }
        let selected = devCacheCandidates.filter { $0.isSelected && $0.status.isReady }
        guard !selected.isEmpty else { dryRunPreview = nil; lastErrorMessage = "请先勾选至少一项可清理的缓存目标。"; return false }
        let trashCount = selected.count(where: { $0.category == .userTrash })
        dryRunPreview = DryRunPreview(
            candidates: selected, selectedBytes: selected.reduce(into: UInt64(0)) { $0 &+= $1.sizeBytes },
            selectedItemCount: selected.reduce(into: 0) { $0 += $1.itemCount },
            skippedBusyCount: devCacheCandidates.count(where: { if case .skippedBusy = $0.status { return true }; return false }),
            protectedCount: devCacheCandidates.count(where: { $0.status == .protectedWhitelist }),
            timedOutCount: devCacheCandidates.count(where: { $0.status == .timedOut }),
            routesToTrashCount: selected.count - trashCount, permanentlyEmptiesTrashCount: trashCount
        )
        return true
    }
    func cancelCacheCleanPreview() { dryRunPreview = nil }

    func confirmCacheClean() async {
        guard !isCleaningCaches else { return }; lastErrorMessage = nil; lastStatusMessage = nil; reloadWhitelistState()
        if let msg = whitelistCorruptedMessage { lastErrorMessage = "安全熔断：\(msg)"; dryRunPreview = nil; return }
        let selected = dryRunPreview?.candidates ?? devCacheCandidates.filter { $0.isSelected && $0.status.isReady }; guard !selected.isEmpty else { dryRunPreview = nil; return }
        isCleaningCaches = true; defer { isCleaningCaches = false }
        do {
            let report = try await devCacheScanner.clean(candidates: selected)
            if let r = report.cacheCleanResult { auditEntries = try auditLogStore.append(CleanerAuditEntry(action: "开发缓存清理", freedBytes: r.freedBytes, itemCount: r.itemCount, routedToTrash: true, details: r.trashedOrCleanedPaths)) }
            if let r = report.userTrashEmptyResult { auditEntries = try auditLogStore.append(CleanerAuditEntry(action: "清空用户废纸篓", freedBytes: r.freedBytes, itemCount: r.itemCount, routedToTrash: false, details: r.trashedOrCleanedPaths)) }
            dryRunPreview = nil; lastRootMtimes = [:]
            lastStatusMessage = report.totalItemCount > 0 ? "已完成清理：\(report.totalItemCount) 项（\(CleanerFormatting.formatBytes(report.totalFreedBytes))）" : (!report.skippedPaths.isEmpty ? "目标正在被运行中的工具使用或受保护，已安全跳过" : "所选缓存已为空")
            isCleaningCaches = false; await refreshDevCacheDryRun()
        } catch { dryRunPreview = nil; lastErrorMessage = error.localizedDescription; reloadWhitelistState() }
    }

    func scheduleAppInspection(at url: URL) { appAnalysisTask?.cancel(); appAnalysisTask = Task { [weak self] in await self?.inspectAppBundle(at: url) } }

    func inspectAppBundle(at url: URL) async {
        appAnalysisGeneration &+= 1; let gen = appAnalysisGeneration
        isAnalyzingApp = true; lastErrorMessage = nil; lastStatusMessage = nil; reloadWhitelistState()
        defer { if appAnalysisGeneration == gen { isAnalyzingApp = false } }
        do {
            let plan = try await appResidualScanner.analyze(appURL: url)
            guard !Task.isCancelled, appAnalysisGeneration == gen else { return }
            appUninstallPlan = plan; includeAppBundleInUninstall = !plan.isProtectedSystemApp
            PluginAppIconCache.shared.prewarmAsync(bundleIDs: plan.bundleID.map { [$0] } ?? [], filePaths: [plan.appURL.path])
        } catch is CancellationError { return } catch { if appAnalysisGeneration == gen { lastErrorMessage = error.localizedDescription } }
    }

    func toggleSafeResidual(id: String) {
        guard var p = appUninstallPlan, let i = p.safeResiduals.firstIndex(where: { $0.id == id }), p.safeResiduals[i].canToggleSelection else { return }
        p.safeResiduals[i].isSelected.toggle(); appUninstallPlan = p
    }
    func togglePersonalData(id: String) {
        guard var p = appUninstallPlan, let i = p.personalData.firstIndex(where: { $0.id == id }), p.personalData[i].canToggleSelection else { return }
        p.personalData[i].isSelected.toggle(); appUninstallPlan = p
    }
    func clearAppUninstallPlan() { appUninstallPlan = nil; includeAppBundleInUninstall = true }

    func confirmAppUninstall() async {
        guard let plan = appUninstallPlan, !isUninstallingApp else { return }; lastErrorMessage = nil; lastStatusMessage = nil; reloadWhitelistState()
        if let msg = whitelistCorruptedMessage { lastErrorMessage = "安全熔断：\(msg)"; return }
        isUninstallingApp = true; defer { isUninstallingApp = false }
        do {
            let res = try appResidualScanner.executeUninstall(plan: plan, includeAppBundle: includeAppBundleInUninstall)
            auditEntries = try auditLogStore.append(CleanerAuditEntry(action: "卸载应用：\(plan.appName)", freedBytes: res.freedBytes, itemCount: res.itemCount, routedToTrash: true, details: res.trashedOrCleanedPaths))
            appUninstallPlan = nil; includeAppBundleInUninstall = true
            lastStatusMessage = "已移至废纸篓：\(plan.appName)（\(res.itemCount) 项，\(CleanerFormatting.formatBytes(res.freedBytes))）"; refreshDiskStatus()
        } catch { lastErrorMessage = error.localizedDescription; reloadWhitelistState() }
    }

    func reloadWhitelistState() {
        applyWhitelistState(whitelistStore.loadState())
    }

    private func applyWhitelistState(_ state: WhitelistLoadState) {
        switch state {
        case let .loaded(paths):
            if whitelistPaths != paths { whitelistPaths = paths }
            if whitelistCorruptedMessage != nil { whitelistCorruptedMessage = nil }
        case let .corrupted(reason):
            if !whitelistPaths.isEmpty { whitelistPaths = [] }
            if whitelistCorruptedMessage != reason { whitelistCorruptedMessage = reason }
        }
    }
    func addWhitelistPath(_ path: String) { performWhitelistEdit { try whitelistStore.addPath(path) } }
    func removeWhitelistPath(_ path: String) { performWhitelistEdit { try whitelistStore.removePath(path) } }
    func resetCorruptedWhitelist() {
        lastErrorMessage = nil
        do { try whitelistStore.resetCorruptedWhitelist(); reloadWhitelistState(); lastStatusMessage = "已重置损坏的白名单配置"; if isSurfaceActive { scheduleDevCacheScan() } }
        catch { lastErrorMessage = error.localizedDescription }
    }
    private func performWhitelistEdit(_ op: () throws -> [String]) {
        lastErrorMessage = nil; do { whitelistPaths = try op(); whitelistCorruptedMessage = nil; if isSurfaceActive { scheduleDevCacheScan() } }
        catch { lastErrorMessage = error.localizedDescription; reloadWhitelistState() }
    }

    func setCategory(_ category: CleanCategory, enabled: Bool) {
        guard category.isDevCache else { return }
        if enabled { enabledCategories.insert(category) } else { enabledCategories.remove(category) }
        defaults.set(enabledCategories.filter(\.isDevCache).map(\.rawValue).sorted(), forKey: categoriesDefaultsKey)
        dryRunPreview = nil; lastRootMtimes = [:]; if isSurfaceActive { scheduleDevCacheScan() }
    }

    func refreshDiskStatus() {
        let caps = Self.measureDiskCapacities(homeDirectory: homeDirectory)
        let trash = devCacheCandidates.first { $0.category == .userTrash }
        applyDiskCapacities(total: caps.total, available: caps.available, trashBytes: trash?.sizeBytes ?? 0, trashItemCount: trash?.itemCount ?? 0)
    }

    private func applyDiskCapacities(total: UInt64, available: UInt64, trashBytes: UInt64, trashItemCount: Int) {
        let updated = DiskSpaceStatus(volumePath: homeDirectory.path, totalBytes: total, availableBytes: available, trashBytes: trashBytes, trashItemCount: trashItemCount, moCLIPath: moCLIPath)
        if diskStatus != updated { diskStatus = updated }
    }

    private func refreshEnvironmentStatusAsync() {
        compactStatusTask?.cancel()
        let home = homeDirectory, detector = moCLIDetector
        let trash = devCacheCandidates.first { $0.category == .userTrash }
        let trashBytes = trash?.sizeBytes ?? 0, trashCount = trash?.itemCount ?? 0
        compactStatusTask = Task { @MainActor [weak self] in
            let res = await Task.detached(priority: .utility) {
                (Self.measureDiskCapacities(homeDirectory: home), detector.detectInstalledCLIPath())
            }.value
            guard !Task.isCancelled, let self else { return }
            if self.moCLIPath != res.1 { self.moCLIPath = res.1 }
            self.applyDiskCapacities(total: res.0.total, available: res.0.available, trashBytes: trashBytes, trashItemCount: trashCount)
        }
    }

    func exportAuditLogJSON() throws -> Data { try auditLogStore.exportJSON() }
    func clearAuditLog() { lastErrorMessage = nil; do { try auditLogStore.clear(); auditEntries = [] } catch { lastErrorMessage = error.localizedDescription } }
}
