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

            HStack(spacing: 5) {
                if let device = store.device {
                    if device.transport == .usb && store.settings.homeLayout.showUsbTetheringButton {
                        usbTetheringButton
                    }

                    if store.settings.homeLayout.showFileTransferButton {
                        HeaderIconButton(
                            systemName: "folder",
                            helpText: "文件传输（手机 ↔ Mac）",
                            tint: .primary
                        ) {
                            openWindow(id: "file-transfer")
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    }

                    if store.settings.homeLayout.showMirrorButton {
                        HeaderIconButton(
                            systemName: "macbook.and.iphone",
                            helpText: "镜像手机屏幕（Mirror）",
                            tint: .primary
                        ) {
                            store.launchMirror()
                        }
                    }

                    if store.settings.homeLayout.showDexButton {
                        HeaderIconButton(
                            systemName: "display",
                            helpText: "打开完整 Galaxy DeX 桌面",
                            tint: .primary
                        ) {
                            store.launchFullDeX()
                        }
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

    private var usbTetheringButton: some View {
        let isActive = store.usbTetheringStatus.isActive
        let isBusy = store.isTogglingUsbTethering || store.usbTetheringStatus.isStarting
        return Button {
            store.toggleUsbTethering()
        } label: {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "personalhotspot")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isActive ? Color(red: 0.12, green: 0.56, blue: 0.24) : .primary)
                }
            }
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? Color.green.opacity(0.18) : Color.primary.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .help(usbTetheringHelpText)
    }

    private var usbTetheringHelpText: String {
        switch store.usbTetheringStatus {
        case .inactive:
            return "有线共享手机网络给电脑（HTTP/SOCKS5 隧道，不断开投屏）"
        case .starting:
            return "正在启动有线网络共享..."
        case .active(let port, let usePhoneVpn, let systemProxyApplied, _):
            let vpnDesc = usePhoneVpn ? "使用手机 VPN" : "绕过手机 VPN 直连"
            let proxyDesc = systemProxyApplied ? "系统代理已开启" : "仅本地代理"
            return "已共享手机网络（127.0.0.1:\(port) · \(vpnDesc) · \(proxyDesc)，点击关闭）"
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
                .frame(width: 26, height: 26)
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
