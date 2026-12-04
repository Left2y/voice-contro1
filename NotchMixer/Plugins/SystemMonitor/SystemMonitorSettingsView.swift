import SwiftUI

struct SystemMonitorSettingsView: View {
    @ObservedObject var store: SystemMonitorStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("系统监控设置").font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(.white)

            segmentedGroup("采样间隔") {
                Picker("采样间隔", selection: $store.refreshIntervalSeconds) {
                    Text("1 秒").tag(1.0); Text("2 秒").tag(2.0); Text("3 秒").tag(3.0)
                }
            }

            segmentedGroup("刘海紧凑角标") {
                Picker("刘海紧凑角标", selection: $store.compactMetricMode) {
                    ForEach(SystemCompactMetricMode.allCases) { Text($0.title).tag($0) }
                }
            }

            if store.compactMetricMode == .memoryRemaining {
                segmentedGroup("内存图表样式") {
                    Picker("内存图表样式", selection: $store.compactMemoryChartStyle) {
                        ForEach(SystemCompactMemoryChartStyle.allCases) { Text($0.title).tag($0) }
                    }
                }
            }

            PluginHairline()

            VStack(alignment: .leading, spacing: 8) {
                Text("可见指标模块").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.8))
                Toggle("P/E 核心柱状图", isOn: $store.showCPUCores)
                Toggle("内存压力与交换分区", isOn: $store.showMemory)
                Toggle("网络速率与今日流量（自动去重隧道）", isOn: $store.showNetwork)
                Toggle("系统功耗与电池健康", isOn: $store.showPower)
                Toggle("蓝牙外设电量（AirPods / 键鼠）", isOn: $store.showPeripherals)
                Toggle("折叠应用占用排行", isOn: $store.showProcesses)
            }
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.88))
            .toggleStyle(.switch)

            PluginHairline()

            VStack(alignment: .leading, spacing: 4) {
                Toggle("启用无特权 SoC 温度探测", isOn: $store.enableThermalProbe)
                    .font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88)).toggleStyle(.switch)
                Text("仅使用无特权公共与动态 IOKit 接口；硬件或沙盒不支持时显示不可用，绝不伪造 0°C。")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.46))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func segmentedGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.8))
            content().pickerStyle(.segmented).labelsHidden()
        }
    }
}
