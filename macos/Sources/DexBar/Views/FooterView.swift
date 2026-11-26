import AppKit
import DexBarCore
import SwiftUI

struct FooterView: View {
    let store: DexStore

    private var cjkBinding: Binding<Bool> {
        Binding(
            get: { store.settings.cjkEnabled },
            set: { store.setCJK($0) }
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            if store.device != nil {
                PerformanceStripView(metrics: store.metrics)
            }

            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text("CJK")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Toggle("", isOn: cjkBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
                .help("中文输入法模式（开启后使用手机输入法打字，Mac 保持 ABC）")

                ScreenPowerButton(
                    isScreenOn: store.device?.isScreenOn ?? true,
                    isDisabled: store.device == nil || store.isTogglingScreen
                ) {
                    store.toggleScreenPower()
                }

                Spacer(minLength: 4)

                if store.runningCount > 0 {
                    Menu {
                        Button("关闭所有运行中的应用窗口") {
                            store.stopAllApps()
                        }
                    } label: {
                        Text("\(store.runningCount) 运行中")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } else {
                    Text("0 运行中")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }

                Button {
                    Task {
                        await store.shutdown()
                        NSApplication.shared.terminate(nil)
                    }
                } label: {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("退出 DexBar")
            }
        }
    }
}

private struct ScreenPowerButton: View {
    let isScreenOn: Bool
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isScreenOn ? "moon.fill" : "sun.max.fill")
                    .font(.system(size: 10.5, weight: .medium))
                Text(isScreenOn ? "关屏" : "亮屏")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(isScreenOn ? Color.secondary : Color.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isScreenOn
                            ? Color.primary.opacity(isHovered ? 0.12 : 0.06)
                            : Color.orange.opacity(isHovered ? 0.22 : 0.14)
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .onHover { isHovered = $0 }
        .help(
            isScreenOn
                ? "关闭手机物理屏幕（同 scrcpy Cmd+O，保持投屏与系统唤醒）"
                : "亮起手机物理屏幕（同 scrcpy Cmd+Shift+O）"
        )
    }
}

private struct PerformanceStripView: View {
    let metrics: DeviceMetrics?

    var body: some View {
        HStack(spacing: 12) {
            MetricBadge(
                systemName: "cpu",
                label: "CPU",
                value: metrics?.cpuPercent.map { "\($0)%" } ?? "--",
                tint: cpuTint(metrics?.cpuPercent)
            )

            MetricBadge(
                systemName: "memorychip",
                label: "内存",
                value: metrics?.memoryPercent.map { "\($0)%" } ?? "--",
                tint: memoryTint(metrics?.memoryPercent)
            )
            .help(memoryTooltip)

            Spacer(minLength: 4)

            MetricBadge(
                systemName: "thermometer.medium",
                label: nil,
                value: metrics?.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "--",
                tint: tempTint(metrics?.temperatureCelsius)
            )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var memoryTooltip: String {
        guard let used = metrics?.memoryUsedMB, let total = metrics?.memoryTotalMB else {
            return "手机内存占用"
        }
        return String(format: "手机内存：%.1f / %.1f GB", Double(used) / 1024.0, Double(total) / 1024.0)
    }

    private func cpuTint(_ value: Int?) -> Color {
        guard let value else { return .secondary }
        if value >= 90 { return .red }
        if value >= 75 { return .orange }
        return .secondary
    }

    private func memoryTint(_ value: Int?) -> Color {
        guard let value else { return .secondary }
        if value >= 90 { return .red }
        if value >= 80 { return .orange }
        return .secondary
    }

    private func tempTint(_ value: Double?) -> Color {
        guard let value else { return .secondary }
        if value >= 44.0 { return .red }
        if value >= 40.0 { return .orange }
        return .secondary
    }
}

private struct MetricBadge: View {
    let systemName: String
    let label: String?
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemName)
                .font(.system(size: 10.5))
                .foregroundStyle(tint)
            if let label {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint == .secondary ? .primary : tint)
        }
    }
}
