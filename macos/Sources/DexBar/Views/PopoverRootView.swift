import DexBarCore
import SwiftUI

struct PopoverRootView: View {
    @Bindable var store: DexStore

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(store: store)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 8)

            if store.device != nil && store.settings.homeLayout.hasVisibleMetrics {
                TopPerformanceStripView(
                    metrics: store.metrics,
                    layout: store.settings.homeLayout,
                    isRefreshing: store.isRefreshingMetrics,
                    onRefresh: { store.manualRefreshMetrics() }
                )
                .padding(.horizontal, 14)
                .padding(.bottom, store.settings.homeLayout.showNetworkTraffic ? 6 : 9)
            }

            if store.device != nil && store.settings.homeLayout.showNetworkTraffic {
                TopNetworkTrafficStripView(traffic: store.networkTraffic)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 9)
            }

            SearchBarView(
                text: $store.searchText,
                onSubmit: {
                    if let first = store.filteredApps.first {
                        store.launchApp(first)
                    }
                }
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 12)

            if store.settings.homeLayout.showPinnedApps,
               store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !store.pinnedApps.isEmpty {
                PinnedAppsView(store: store)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)

                Divider()
                    .opacity(0.45)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            AppListView(store: store)
                .padding(.horizontal, 14)

            if let msg = store.statusMessage {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
            }

            Divider()
                .opacity(0.45)
                .padding(.top, 8)

            FooterView(store: store)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .frame(width: 356, height: 600)
        .background(.ultraThinMaterial)
        .onAppear {
            store.setPopoverVisible(true)
        }
        .onDisappear {
            store.setPopoverVisible(false)
        }
    }
}

private struct TopPerformanceStripView: View {
    let metrics: DeviceMetrics?
    let layout: HomeLayoutSettings
    let isRefreshing: Bool
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("性能监控条")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()

            HStack(spacing: 6) {
                if layout.showCpu {
                    metricText(
                        "CPU: \(metrics?.cpuPercent.map { "\($0)%" } ?? "--")",
                        tint: cpuTint(metrics?.cpuPercent)
                    )
                }
                if layout.showCpu && (layout.showMemory || layout.showTemperature) {
                    dotSeparator
                }
                if layout.showMemory {
                    metricText(
                        "RAM: \(metrics?.memoryPercent.map { "\($0)%" } ?? "--")",
                        tint: memoryTint(metrics?.memoryPercent)
                    )
                    .help(memoryTooltip)
                }
                if layout.showMemory && layout.showTemperature {
                    dotSeparator
                }
                if layout.showTemperature {
                    metricText(
                        metrics?.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "--",
                        tint: tempTint(metrics?.temperatureCelsius)
                    )
                }
                Spacer(minLength: 0)

                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                        .animation(isRefreshing ? .linear(duration: 0.7).repeatForever(autoreverses: false) : nil, value: isRefreshing)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .disabled(isRefreshing)
                .help("立即刷新性能指标")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
        }
    }

    private var dotSeparator: some View {
        Text("·")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary)
    }

    private func metricText(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(tint)
            .lineLimit(1)
    }

    private var memoryTooltip: String {
        guard let used = metrics?.memoryUsedMB, let total = metrics?.memoryTotalMB else {
            return "手机内存占用"
        }
        return String(format: "手机内存：%.1f / %.1f GB", Double(used) / 1024.0, Double(total) / 1024.0)
    }

    private func cpuTint(_ value: Int?) -> Color {
        guard let value else { return .primary }
        if value >= 90 { return .red }
        if value >= 75 { return .orange }
        return .primary
    }

    private func memoryTint(_ value: Int?) -> Color {
        guard let value else { return .primary }
        if value >= 90 { return .red }
        if value >= 80 { return .orange }
        return .primary
    }

    private func tempTint(_ value: Double?) -> Color {
        guard let value else { return .primary }
        if value >= 44.0 { return .red }
        if value >= 40.0 { return .orange }
        return .primary
    }
}

private struct TopNetworkTrafficStripView: View {
    let traffic: NetworkTrafficMetrics?

    var body: some View {
        HStack(spacing: 8) {
            Text("网络流量条")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()

            HStack(spacing: 5) {
                speedLabel(prefix: "↓", value: traffic?.downloadBytesPerSec)
                speedLabel(prefix: "↑", value: traffic?.uploadBytesPerSec)

                Text("·")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)

                usageLabel(prefix: "日 ", bytes: traffic?.daily.total.totalBytes)
                usageLabel(prefix: "月 ", bytes: traffic?.monthly.total.totalBytes)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .help(trafficTooltip)
        }
    }

    private func speedLabel(prefix: String, value: Double?) -> some View {
        let formatted = value.map { NetworkTrafficMetrics.formatSpeed($0) } ?? "--"
        return Text("\(prefix)\(formatted)")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func usageLabel(prefix: String, bytes: UInt64?) -> some View {
        let formatted = bytes.map { NetworkTrafficMetrics.formatBytes($0) } ?? "--"
        return Text("\(prefix)\(formatted)")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private var trafficTooltip: String {
        guard let traffic else {
            return "正在采集手机网络流量..."
        }
        return [
            formatBucketSummary(
                title: "今日（\(traffic.dayKey)）",
                totals: traffic.daily
            ),
            formatBucketSummary(
                title: "本月（\(traffic.monthKey)，每月 1 号重置）",
                totals: traffic.monthly
            )
        ].joined(separator: "\n\n")
    }

    private func formatBucketSummary(title: String, totals: NetworkTrafficTotals) -> String {
        let total = totals.total
        var detailParts = [
            "Wi-Fi \(NetworkTrafficMetrics.formatBytes(totals.wifi.totalBytes))",
            "移动数据 \(NetworkTrafficMetrics.formatBytes(totals.cellular.totalBytes))"
        ]
        if totals.other.totalBytes > 0 {
            detailParts.append("有线/其他 \(NetworkTrafficMetrics.formatBytes(totals.other.totalBytes))")
        }
        return "\(title)：\(NetworkTrafficMetrics.formatBytes(total.totalBytes))（↓\(NetworkTrafficMetrics.formatBytes(total.rxBytes)) / ↑\(NetworkTrafficMetrics.formatBytes(total.txBytes))）\n" + detailParts.joined(separator: " · ")
    }
}
