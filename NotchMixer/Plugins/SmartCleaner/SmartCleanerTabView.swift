import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SmartCleanerTabView: View {
    @ObservedObject var store: SmartCleanerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDropTargeted = false

    var body: some View {
        let smoothMotion = AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)
        VStack(spacing: 10) {
            if let c = store.whitelistCorruptedMessage { corruptedBanner(c).transition(.opacity) }
            else if let err = store.lastErrorMessage { feedbackBanner(err, tint: PluginPalette.coral, symbol: "exclamationmark.triangle.fill").transition(.opacity) }
            else if let ok = store.lastStatusMessage { feedbackBanner(ok, tint: PluginPalette.mint, symbol: "checkmark.circle.fill").transition(.opacity) }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) { diskAndTrashCapsule; cacheSlimmerSection }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1).padding(.vertical, 4)
                VStack(alignment: .leading, spacing: 10) {
                    appDropZone
                    if let plan = store.appUninstallPlan {
                        appUninstallPreviewCard(plan)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                    } else {
                        recentAuditSection
                            .transition(.opacity)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(smoothMotion, value: store.whitelistCorruptedMessage != nil)
        .animation(smoothMotion, value: store.lastErrorMessage != nil)
        .animation(smoothMotion, value: store.lastStatusMessage != nil)
        .animation(smoothMotion, value: store.appUninstallPlan?.appURL)
        .animation(smoothMotion, value: store.dryRunPreview != nil)
        .accessibilityElement(children: .contain).accessibilityLabel("SmartCleaner 安全清理与卸载面板")
    }

    private var diskAndTrashCapsule: some View {
        let s = store.diskStatus, usedFrac = s?.usedFraction ?? 0
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(PluginPalette.mint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("可用空间 \(s.map { CleanerFormatting.formatBytes($0.availableBytes) } ?? "计算中")").font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.94)).contentTransition(.numericText())
                    Text("总容量 \(s.map { CleanerFormatting.formatBytes($0.totalBytes) } ?? "--") · ~/.Trash \(s.map { CleanerFormatting.formatBytes($0.trashBytes) } ?? "--") (\(s?.trashItemCount ?? 0) 项)").font(.system(size: 9.5, weight: .medium, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.52)).lineLimit(1).contentTransition(.numericText())
                }
                Spacer(minLength: 4)
                if store.moCLIPath != nil { PluginPillBadge(text: "mo CLI", color: PluginPalette.mint, textOpacity: 1, fillOpacity: 0.14, design: .monospaced) }
            }
            DiskUsageBarCanvas(usedFraction: usedFrac)
                .frame(height: 5).allowsHitTesting(false).accessibilityHidden(true)
                .animation(AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion), value: usedFrac)
        }.pluginCard(fillOpacity: 0.05, strokeOpacity: 0.07, padding: 10)
    }

    private var cacheSlimmerSection: some View {
        let selCount = store.devCacheCandidates.count(where: { $0.isSelected && $0.status.isReady }), canClean = selCount > 0 && store.whitelistCorruptedMessage == nil
        let snappyMotion = AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("开发缓存瘦身").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                PluginPillBadge(text: "Dry-Run", textOpacity: 0.54, fillOpacity: 0.07, design: .monospaced); Spacer()
                Button("全选/反选") {
                    withAnimation(snappyMotion) {
                        store.setAllCacheCandidatesSelected(!store.devCacheCandidates.filter(\.canToggleSelection).allSatisfy(\.isSelected))
                    }
                }
                    .buttonStyle(.appleTactile(scale: 0.94)).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.62)).disabled(store.devCacheCandidates.isEmpty || store.isScanningCaches || store.isCleaningCaches)
                AppleRefreshIconButton(
                    isRefreshing: store.isScanningCaches,
                    size: 24,
                    iconSize: 10.5,
                    fillOpacity: 0.07,
                    help: "重新扫描开发缓存（仅只读测量大小）",
                    accessibilityLabel: "重新扫描开发缓存"
                ) { Task { await store.refreshDevCacheDryRun() } }
            }
            if store.isScanningCaches && store.devCacheCandidates.isEmpty {
                VStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在安全只读统计开发缓存...").font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.55)) }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.devCacheCandidates.isEmpty {
                VStack(spacing: 6) { Image(systemName: "sparkles").font(.system(size: 18)).foregroundStyle(PluginPalette.mint.opacity(0.7)); Text("未启用扫描目录").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.78)); Text("可在设置中勾选需要扫描的开发缓存").font(.system(size: 9.5, design: .rounded)).foregroundStyle(.white.opacity(0.45)) }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) { LazyVStack(spacing: 5) { ForEach(store.devCacheCandidates) { cacheCandidateRow($0) } }.padding(.vertical, 2) }.scrollIndicators(.never).frame(maxHeight: .infinity)
            }
            if let p = store.dryRunPreview {
                dryRunConfirmationCard(p)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            } else {
                Button { _ = store.prepareCacheCleanPreview() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "eye").font(.system(size: 11, weight: .semibold))
                        Text(selCount > 0 ? "预览并清理 (\(CleanerFormatting.formatBytes(store.selectedCacheBytes)))" : "预览并清理").font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit()).contentTransition(.numericText())
                    }.frame(maxWidth: .infinity).frame(height: 30).background(canClean ? PluginPalette.mint.opacity(0.22) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous)).foregroundStyle(canClean ? PluginPalette.mint : Color.white.opacity(0.36)).contentShape(Rectangle())
                }.buttonStyle(.appleTactile(scale: 0.97)).animation(snappyMotion, value: canClean).disabled(!canClean || store.isScanningCaches || store.isCleaningCaches)
            }
        }.pluginCard(fillOpacity: 0.04, strokeOpacity: 0.06)
    }

    private func cacheCandidateRow(_ c: CleanCandidate) -> some View {
        Button { store.toggleCacheCandidate(id: c.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: c.isSelected ? "checkmark.square.fill" : "square").font(.system(size: 12, weight: .semibold)).foregroundStyle(c.isSelected ? PluginPalette.mint : .white.opacity(c.canToggleSelection ? 0.45 : 0.18)).contentTransition(.symbolEffect(.replace))
                Image(systemName: c.category.symbolName).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(c.existsOnDisk ? 0.72 : 0.30)).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(c.title).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(c.existsOnDisk ? 0.90 : 0.44)).lineLimit(1)
                        if let b = c.status.badgeText { PluginPillBadge(text: b, color: badgeTint(c.status), textOpacity: 1, fillOpacity: 0.15, fontSize: 8) }
                    }
                    Text(CleanerFormatting.abbreviatedHomePath(c.path, homePath: store.homeDirectory.path)).font(.system(size: 8.5, design: .monospaced)).foregroundStyle(.white.opacity(0.36)).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(c.existsOnDisk ? CleanerFormatting.formatBytes(c.sizeBytes) : "未创建").font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(c.existsOnDisk && c.sizeBytes > 0 ? 0.86 : 0.34)).contentTransition(.numericText())
                    if c.existsOnDisk && c.itemCount > 0 { Text("\(c.itemCount) 项").font(.system(size: 8, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.38)) }
                }
            }.padding(.horizontal, 8).padding(.vertical, 6).background(Color.white.opacity(c.isSelected ? 0.065 : 0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
        }.buttonStyle(.appleTactile(scale: 0.985, hoverBrightness: 0.03)).animation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion), value: c.isSelected).disabled(!c.canToggleSelection || store.isCleaningCaches)
    }

    private func dryRunConfirmationCard(_ p: DryRunPreview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text("确认清理预览").font(.system(size: 10.5, weight: .bold, design: .rounded)).foregroundStyle(PluginPalette.amber); Spacer(); Text("\(p.selectedItemCount) 项 · \(CleanerFormatting.formatBytes(p.selectedBytes))").font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.92)).contentTransition(.numericText()) }
            if p.permanentlyEmptiesTrashCount > 0 { Text("注意：选中的 ~/.Trash 内容将被永久清空，其余缓存移入废纸篓。").font(.system(size: 9, design: .rounded)).foregroundStyle(PluginPalette.coral.opacity(0.92)) }
            else if p.routesToTrashCount > 0 { Text("开发缓存子项将移入用户废纸篓，可随时恢复。").font(.system(size: 9, design: .rounded)).foregroundStyle(.white.opacity(0.62)) }
            HStack(spacing: 8) {
                Button("取消") { store.cancelCacheCleanPreview() }.buttonStyle(.appleTactile(scale: 0.96)).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.75)).frame(maxWidth: .infinity).frame(height: 26).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                Button { Task { await store.confirmCacheClean() } } label: { Text(store.isCleaningCaches ? "清理中..." : "确认执行").font(.system(size: 10.5, weight: .bold, design: .rounded)).foregroundStyle(.black.opacity(0.9)).frame(maxWidth: .infinity).frame(height: 26).background(PluginPalette.mint, in: RoundedRectangle(cornerRadius: 7)) }.buttonStyle(.appleTactile(scale: 0.96)).disabled(store.isCleaningCaches)
            }
        }.padding(8).background(PluginPalette.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous)).overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(PluginPalette.amber.opacity(0.35), lineWidth: 1).allowsHitTesting(false) }
    }

    private var appDropZone: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isDropTargeted ? PluginPalette.mint : .white.opacity(0.65))
                    .offset(y: (!reduceMotion && isDropTargeted) ? 2 : 0)
                VStack(alignment: .leading, spacing: 2) {
                    Text("拖拽 .app 到此安全卸载").font(.system(size: 11.5, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                    Text("自动识别残留缓存与个人数据，全链路仅走废纸篓").font(.system(size: 9, design: .rounded)).foregroundStyle(.white.opacity(0.48)).lineLimit(1)
                }
                Spacer(minLength: 4)
                PluginActionPill(title: "选择 .app...", color: PluginPalette.mint, fillOpacity: 0.15, fontSize: 10, horizontalPadding: 9, verticalPadding: 5, isDisabled: store.isAnalyzingApp || store.isUninstallingApp) { presentAppPicker() }
            }
            if store.isAnalyzingApp { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("正在分析应用残留与配置引用...").font(.system(size: 9.5, design: .rounded)).foregroundStyle(.white.opacity(0.60)) } }
        }.padding(10).frame(maxWidth: .infinity).background((isDropTargeted ? PluginPalette.mint.opacity(0.14) : Color.white.opacity(0.045)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isDropTargeted ? PluginPalette.mint : Color.white.opacity(0.14), style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [5, 4])).allowsHitTesting(false) }
        .scaleEffect(reduceMotion ? 1.0 : (isDropTargeted ? 1.015 : 1.0))
        .animation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleAppDrop)
    }

    private func appUninstallPreviewCard(_ plan: AppUninstallPlan) -> some View {
        let icon = plan.bundleID.flatMap { AppIconCache.shared.icon(for: $0) } ?? NSWorkspace.shared.icon(forFile: plan.appURL.path)
        let selectedBytes = plan.selectedTrashBytes(includeAppBundle: store.includeAppBundleInUninstall)
        let totalCount = plan.safeResiduals.count(where: { $0.isSelected && $0.status.isReady }) + plan.personalData.count(where: { $0.isSelected && $0.status.isReady }) + ((store.includeAppBundleInUninstall && !plan.isProtectedSystemApp) ? 1 : 0)
        let canTrash = !plan.isProtectedSystemApp && totalCount > 0 && store.whitelistCorruptedMessage == nil

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(nsImage: icon).resizable().scaledToFit().frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(plan.appName).font(.system(size: 11.5, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.94)).lineLimit(1)
                    Text("\(plan.bundleID ?? "未知 Bundle ID") · \(CleanerFormatting.formatBytes(plan.appSizeBytes))").font(.system(size: 8.5, design: .monospaced)).foregroundStyle(.white.opacity(0.48)).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Button { store.clearAppUninstallPlan() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.white.opacity(0.45)) }.buttonStyle(.appleTactile(scale: 0.90)).accessibilityLabel("清除待卸载应用")
            }
            if plan.isProtectedSystemApp, let reason = plan.protectionReason {
                Text(reason).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(PluginPalette.coral).padding(.horizontal, 8).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading).background(PluginPalette.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    if !plan.isProtectedSystemApp {
                        Toggle(isOn: $store.includeAppBundleInUninstall) {
                            HStack { Text("应用本体 (.app)").font(.system(size: 10, weight: .semibold, design: .rounded)); Spacer(); Text(CleanerFormatting.formatBytes(plan.appSizeBytes)).font(.system(size: 9.5, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.60)) }
                        }.toggleStyle(.checkbox).foregroundStyle(.white.opacity(0.88))
                    }
                    residualSection("安全残留（默认勾选）", subtitle: "Caches / Saved State / Logs / LaunchAgents", tint: PluginPalette.mint, candidates: plan.safeResiduals, onToggle: store.toggleSafeResidual)
                    residualSection("个人数据（默认保留）", subtitle: "默认不勾选，仅勾选确认后才移至废纸篓", tint: PluginPalette.amber, candidates: plan.personalData, onToggle: store.togglePersonalData)
                    if !plan.sharedKeptPaths.isEmpty { refGroup("共享路径已跳过 (\(plan.sharedKeptPaths.count))", items: plan.sharedKeptPaths.map { CleanerFormatting.abbreviatedHomePath($0, homePath: store.homeDirectory.path) }, tint: .blue) }
                    if !plan.configReferences.isEmpty { refGroup("配置文件只读引用（不会修改）", items: plan.configReferences, tint: .purple) }
                }.padding(.vertical, 2)
            }.scrollIndicators(.never).frame(maxHeight: .infinity)

            Button { Task { await store.confirmAppUninstall() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash").font(.system(size: 11, weight: .semibold))
                    Text(store.isUninstallingApp ? "正在移至废纸篓..." : "移至废纸篓 (\(totalCount) 项 · \(CleanerFormatting.formatBytes(selectedBytes)))").font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit()).contentTransition(.numericText())
                }.frame(maxWidth: .infinity).frame(height: 30).background(canTrash ? PluginPalette.coral.opacity(0.24) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous)).foregroundStyle(canTrash ? PluginPalette.coral : Color.white.opacity(0.36)).contentShape(Rectangle())
            }.buttonStyle(.appleTactile(scale: 0.97)).disabled(!canTrash || store.isUninstallingApp)
        }.pluginCard(fillOpacity: 0.04, strokeOpacity: 0.06)
    }

    private func residualSection(_ title: String, subtitle: String, tint: Color, candidates: [CleanCandidate], onToggle: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(title).font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(tint); Spacer(); Text("\(candidates.count) 项").font(.system(size: 9, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.45)) }
            Text(subtitle).font(.system(size: 8.5, design: .rounded)).foregroundStyle(.white.opacity(0.40))
            if candidates.isEmpty { Text("无匹配项目").font(.system(size: 9, design: .rounded)).foregroundStyle(.white.opacity(0.32)).padding(.vertical, 2) }
            else {
                ForEach(candidates) { c in
                    Button { onToggle(c.id) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: c.isSelected ? "checkmark.square.fill" : "square").font(.system(size: 11)).foregroundStyle(c.isSelected ? tint : .white.opacity(0.40)).contentTransition(.symbolEffect(.replace))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.title).font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.86)).lineLimit(1)
                                Text(CleanerFormatting.abbreviatedHomePath(c.path, homePath: store.homeDirectory.path)).font(.system(size: 8, design: .monospaced)).foregroundStyle(.white.opacity(0.35)).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 4)
                            if let b = c.status.badgeText { Text(b).font(.system(size: 8, weight: .semibold, design: .rounded)).foregroundStyle(badgeTint(c.status)) }
                            else { Text(CleanerFormatting.formatBytes(c.sizeBytes)).font(.system(size: 9, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.60)) }
                        }.padding(.vertical, 2).contentShape(Rectangle())
                    }.buttonStyle(.appleTactile(scale: 0.985, hoverBrightness: 0.03)).animation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion), value: c.isSelected).disabled(!c.canToggleSelection)
                }
            }
        }.padding(7).background(Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func refGroup(_ title: String, items: [String], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 9.5, weight: .bold, design: .rounded)).foregroundStyle(tint.opacity(0.9))
            ForEach(items, id: \.self) { Text($0).font(.system(size: 8.5, design: .monospaced)).foregroundStyle(.white.opacity(0.55)).lineLimit(2).truncationMode(.middle) }
        }.padding(7).frame(maxWidth: .infinity, alignment: .leading).background(Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var recentAuditSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack { Text("最近操作记录").font(.system(size: 11.5, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.90)); Spacer(); Text("最多保留 100 条").font(.system(size: 8.5, design: .rounded)).foregroundStyle(.white.opacity(0.40)) }
            if store.auditEntries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 18)).foregroundStyle(.white.opacity(0.32))
                    Text("尚无清理或卸载记录").font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.55))
                    Text("所有应用卸载将路由到废纸篓，并在此留存审计摘要").font(.system(size: 9, design: .rounded)).foregroundStyle(.white.opacity(0.36)).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 5) {
                        ForEach(store.auditEntries.prefix(12)) { e in
                            HStack(spacing: 8) {
                                Image(systemName: e.routedToTrash ? "trash.circle.fill" : "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(e.routedToTrash ? PluginPalette.mint : PluginPalette.amber)
                                VStack(alignment: .leading, spacing: 1) { Text(e.action).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88)).lineLimit(1); Text(e.timestamp.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 8.5, design: .rounded)).foregroundStyle(.white.opacity(0.40)) }
                                Spacer(minLength: 4)
                                VStack(alignment: .trailing, spacing: 1) { Text(CleanerFormatting.formatBytes(e.freedBytes)).font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.85)); Text(e.routedToTrash ? "已入废纸篓" : "已清空").font(.system(size: 8, design: .rounded)).foregroundStyle((e.routedToTrash ? PluginPalette.mint : PluginPalette.amber).opacity(0.85)) }
                            }.padding(.horizontal, 8).padding(.vertical, 6).background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.scrollIndicators(.never).frame(maxHeight: .infinity)
            }
        }.pluginCard(fillOpacity: 0.04, strokeOpacity: 0.06)
    }

    private func corruptedBanner(_ msg: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "shield.slash.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(PluginPalette.coral)
            Text("安全熔断：\(msg)").font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.92)).lineLimit(2); Spacer()
            PluginActionPill(title: "重置白名单", color: PluginPalette.coral, fillOpacity: 0.18, fontSize: 9.5, horizontalPadding: 8, verticalPadding: 4) { store.resetCorruptedWhitelist() }
        }.padding(.horizontal, 10).padding(.vertical, 7).background(PluginPalette.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 9)).overlay { RoundedRectangle(cornerRadius: 9).stroke(PluginPalette.coral.opacity(0.40), lineWidth: 1).allowsHitTesting(false) }
    }

    private func feedbackBanner(_ msg: String, tint: Color, symbol: String) -> some View {
        HStack(spacing: 7) { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint); Text(msg).font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.88)).lineLimit(2); Spacer() }
            .padding(.horizontal, 10).padding(.vertical, 6).background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private func badgeTint(_ s: CandidateStatus) -> Color {
        switch s { case .ready: PluginPalette.mint; case .skippedBusy: PluginPalette.amber; case .timedOut: PluginPalette.coral; case .protectedWhitelist: .blue }
    }

    private func presentAppPicker() {
        let s = store, p = NSOpenPanel()
        p.title = "选择要安全卸载的应用程序 (.app)"; p.allowedContentTypes = [.applicationBundle]
        p.canChooseFiles = true; p.canChooseDirectories = false; p.allowsMultipleSelection = false
        p.treatsFilePackagesAsDirectories = false; p.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true); NSApp.activate()
        Task { @MainActor in if await p.begin() == .OK, let u = p.url { s.scheduleAppInspection(at: u) } }
    }

    private func handleAppDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        let s = store
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? NSString).map { URL(fileURLWithPath: $0 as String) }
            guard let url, url.pathExtension.lowercased() == "app" else { return }
            Task { @MainActor in s.scheduleAppInspection(at: url) }
        }
        return true
    }
}

private struct DiskUsageBarCanvas: View, @MainActor Animatable {
    var usedFraction: Double

    var animatableData: Double {
        get { usedFraction }
        set { usedFraction = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let r = size.height / 2
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: r), with: .color(.white.opacity(0.10)))
            let w = max(0, min(size.width, size.width * CGFloat(usedFraction)))
            if w > 0 { ctx.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: size.height), cornerRadius: r), with: .color((usedFraction > 0.88 ? PluginPalette.coral : PluginPalette.mint).opacity(0.85))) }
        }
    }
}
