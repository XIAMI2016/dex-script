import AppKit
import DexBarCore
import SwiftUI

struct HeaderView: View {
    let store: DexStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 8) {
            if let device = store.device {
                Text(device.modelName)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)

                Text(device.transport.rawValue)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(device.transport == .usb ? Color(red: 0.12, green: 0.52, blue: 0.22) : .blue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(device.transport == .usb ? Color.green.opacity(0.18) : Color.blue.opacity(0.16))
                    )

                if let battery = device.batteryLevel {
                    HStack(spacing: 3) {
                        Image(systemName: batteryIconName(for: battery))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text("\(battery)%")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text("未连接手机")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                if store.device != nil {
                    HeaderIconButton(
                        systemName: "folder",
                        helpText: "文件传输（手机 ↔ Mac）",
                        tint: .primary
                    ) {
                        openWindow(id: "file-transfer")
                        NSApp.activate(ignoringOtherApps: true)
                    }

                    HeaderIconButton(
                        systemName: "macbook.and.iphone",
                        helpText: "镜像手机屏幕（Mirror）",
                        tint: .primary
                    ) {
                        store.launchMirror()
                    }

                    HeaderIconButton(
                        systemName: "display",
                        helpText: "打开完整 Galaxy DeX 桌面",
                        tint: .primary
                    ) {
                        store.launchFullDeX()
                    }
                } else {
                    HeaderIconButton(
                        systemName: "arrow.clockwise",
                        helpText: "重新检测手机连接",
                        tint: .primary
                    ) {
                        Task { await store.refreshDevice(loadAppsIfNeeded: true) }
                    }
                }

                HeaderIconButton(
                    systemName: "gearshape",
                    helpText: "打开设置",
                    tint: .primary
                ) {
                    store.refreshCacheStats()
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
    }

    private func batteryIconName(for level: Int) -> String {
        switch level {
        case 85...100: return "battery.100"
        case 60..<85: return "battery.75"
        case 35..<60: return "battery.50"
        case 15..<35: return "battery.25"
        default: return "battery.0"
        }
    }
}

private struct HeaderIconButton: View {
    let systemName: String
    let helpText: String
    let tint: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.12 : 0.06))
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { isHovered = $0 }
    }
}
