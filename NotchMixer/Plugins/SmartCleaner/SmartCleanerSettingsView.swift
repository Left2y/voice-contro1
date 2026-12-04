import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SmartCleanerSettingsView: View {
    @ObservedObject var store: SmartCleanerStore
    @State private var newWhitelistPath = ""
    @State private var exportFeedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            whitelistSection
            categoriesSection
            auditSection
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("SmartCleaner 设置")
    }

    private var whitelistSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("受保护白名单路径").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                Spacer()
                PluginActionPill(title: "选取路径...", color: PluginPalette.mint, fillOpacity: 0.15, fontSize: 10, horizontalPadding: 9, verticalPadding: 4) { presentPicker() }
            }
            if let corrupted = store.whitelistCorruptedMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(PluginPalette.coral)
                    Text("Fail-Closed 熔断已生效：\(corrupted)").font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.90))
                    Spacer()
                    PluginActionPill(title: "重置白名单", color: PluginPalette.coral, fillOpacity: 0.18, fontSize: 9.5, horizontalPadding: 8, verticalPadding: 4) { store.resetCorruptedWhitelist() }
                }.padding(8).background(PluginPalette.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 6) {
                TextField("输入要永久跳过清理的路径（如 ~/Library/Caches/MyTool）", text: $newWhitelistPath).textFieldStyle(.roundedBorder).font(.system(size: 10, design: .monospaced))
                Button("添加") {
                    let t = newWhitelistPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return }
                    store.addWhitelistPath(t); newWhitelistPath = ""
                }.buttonStyle(.plain).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.black.opacity(0.9))
                .padding(.horizontal, 10).frame(height: 24).background(PluginPalette.mint, in: RoundedRectangle(cornerRadius: 6))
                .disabled(newWhitelistPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.whitelistCorruptedMessage != nil)
            }
            Text("内置系统与卷废纸篓强制保护（不可移除）").font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.48))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 6)], alignment: .leading, spacing: 5) {
                ForEach(CleanerWhitelistStore.builtInProtectedDisplayPaths, id: \.self) { path in
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").font(.system(size: 8.5)).foregroundStyle(.blue.opacity(0.85))
                        Text(path).font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }.padding(.horizontal, 7).padding(.vertical, 4).background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            if store.whitelistPaths.isEmpty {
                Text("暂无自定义白名单路径").font(.system(size: 9.5, design: .rounded)).foregroundStyle(.white.opacity(0.38))
            } else {
                ForEach(store.whitelistPaths, id: \.self) { path in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill").font(.system(size: 10)).foregroundStyle(PluginPalette.mint)
                        Text(CleanerFormatting.abbreviatedHomePath(path, homePath: store.homeDirectory.path)).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.white.opacity(0.85)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { store.removeWhitelistPath(path) } label: { Image(systemName: "trash").font(.system(size: 10)).foregroundStyle(PluginPalette.coral.opacity(0.85)) }
                            .buttonStyle(.plain).disabled(store.whitelistCorruptedMessage != nil).accessibilityLabel("移除白名单 \(path)")
                    }.padding(.horizontal, 8).padding(.vertical, 5).background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }.pluginCard(fillOpacity: 0.04, strokeOpacity: 0.06, padding: 11)
    }

    private var categoriesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("开发缓存扫描类别").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 6) {
                ForEach(CleanCategory.devCacheCategories) { cat in
                    Toggle(isOn: Binding(get: { store.enabledCategories.contains(cat) }, set: { store.setCategory(cat, enabled: $0) })) {
                        HStack(spacing: 6) {
                            Image(systemName: cat.symbolName).font(.system(size: 10)).foregroundStyle(PluginPalette.mint.opacity(0.85)).frame(width: 14)
                            Text(cat.displayName).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.86)).lineLimit(1)
                        }
                    }.toggleStyle(.switch).controlSize(.mini)
                }
            }
        }.pluginCard(fillOpacity: 0.04, strokeOpacity: 0.06, padding: 11)
    }

    private var auditSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("操作审计日志 (\(store.auditEntries.count)/\(CleanerAuditLogStore.maxEntries))").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                Spacer()
                if !store.auditEntries.isEmpty {
                    Button("清空记录") { store.clearAuditLog() }.buttonStyle(.plain).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.56))
                }
                PluginActionPill(title: "导出 JSON...", color: PluginPalette.mint, fillOpacity: 0.15, fontSize: 10, horizontalPadding: 9, verticalPadding: 4) { exportAuditLog() }
            }
            if let exportFeedback { Text(exportFeedback).font(.system(size: 9, design: .rounded)).foregroundStyle(PluginPalette.mint) }
            if store.auditEntries.isEmpty {
                Text("暂无审计历史记录").font(.system(size: 10, design: .rounded)).foregroundStyle(.white.opacity(0.40)).padding(.vertical, 4)
            } else {
                LazyVStack(spacing: 5) {
                    ForEach(store.auditEntries) { e in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(e.action).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88))
                                Text(e.timestamp.formatted(date: .numeric, time: .standard)).font(.system(size: 8.5, design: .monospaced)).foregroundStyle(.white.opacity(0.42))
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("\(CleanerFormatting.formatBytes(e.freedBytes)) · \(e.itemCount) 项").font(.system(size: 9.5, design: .rounded).monospacedDigit()).foregroundStyle(.white.opacity(0.84))
                                Text(e.routedToTrash ? "路由至废纸篓" : "清空废纸篓").font(.system(size: 8, design: .rounded)).foregroundStyle(e.routedToTrash ? PluginPalette.mint : PluginPalette.coral)
                            }
                        }.padding(.horizontal, 8).padding(.vertical, 5).background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }.pluginCard(fillOpacity: 0.04, strokeOpacity: 0.06, padding: 11)
    }

    private func presentPicker() {
        let s = store, p = NSOpenPanel()
        p.title = "选择要加入白名单的目录或文件"; p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = false
        NSApp.activate()
        Task { @MainActor in if await p.begin() == .OK, let u = p.url { s.addWhitelistPath(u.path) } }
    }

    private func exportAuditLog() {
        let s = store, p = NSSavePanel()
        p.title = "导出 SmartCleaner 审计日志"; p.allowedContentTypes = [.json]; p.nameFieldStringValue = "smart-cleaner-audit.json"
        NSApp.activate()
        Task { @MainActor in
            guard await p.begin() == .OK, let u = p.url else { return }
            do { try s.exportAuditLogJSON().write(to: u, options: .atomic); exportFeedback = "已导出审计日志至 \(u.lastPathComponent)" }
            catch { exportFeedback = "导出失败：\(error.localizedDescription)" }
        }
    }
}
