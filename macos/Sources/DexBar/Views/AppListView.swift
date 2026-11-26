import DexBarCore
import SwiftUI

struct AppListView: View {
    @Bindable var store: DexStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("全部应用")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                HStack(spacing: 2) {
                    ForEach(AppFilterMode.allCases, id: \.self) { mode in
                        Button {
                            store.filterMode = mode
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 11, weight: store.filterMode == mode ? .semibold : .regular))
                                .foregroundStyle(store.filterMode == mode ? .primary : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(store.filterMode == mode ? Color(nsColor: .controlBackgroundColor) : .clear)
                                        .shadow(color: .black.opacity(store.filterMode == mode ? 0.08 : 0), radius: 1, y: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                )
            }

            if store.isLoadingApps && store.apps.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在读取手机应用列表...")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.device == nil {
                VStack(spacing: 6) {
                    Image(systemName: "cable.connector")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    Text("请通过 USB 或 Wi-Fi 连接手机")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.filteredApps.isEmpty {
                VStack(spacing: 6) {
                    Text("未找到匹配的应用")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 2) {
                        ForEach(store.filteredApps) { app in
                            AppListRow(
                                app: app,
                                icon: store.icons[app.packageName],
                                isPinned: store.isPinned(app.packageName),
                                isRunning: store.runningPackages.contains(app.packageName),
                                onLaunch: { store.launchApp(app) },
                                onLaunchLandscape: { store.launchApp(app, landscape: true) },
                                onTogglePin: { store.togglePin(app.packageName) },
                                onStop: { store.stopApp(app.packageName) }
                            )
                            .onAppear {
                                if store.device?.transport == .usb {
                                    store.requestIconIfNeeded(for: app.packageName)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
}

private struct AppListRow: View {
    let app: PhoneApp
    let icon: NSImage?
    let isPinned: Bool
    let isRunning: Bool
    let onLaunch: () -> Void
    let onLaunchLandscape: () -> Void
    let onTogglePin: () -> Void
    let onStop: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            AppIconView(app: app, image: icon, size: 26, cornerRadius: 6)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(app.displayName)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if isRunning {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                    }
                }
            }

            Spacer(minLength: 4)

            if isHovered {
                HStack(spacing: 4) {
                    Button(action: onLaunchLandscape) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("横屏打开")

                    Button(action: onTogglePin) {
                        Image(systemName: isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 11.5))
                            .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(isPinned ? "移出常用 App" : "钉选到常用 App")
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
        )
        .onTapGesture(perform: onLaunch)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("竖屏打开") { onLaunch() }
            Button("横屏打开") { onLaunchLandscape() }
            if isRunning {
                Divider()
                Button("关闭该应用窗口") { onStop() }
            }
            Divider()
            Button(isPinned ? "移出常用 App" : "钉选到常用 App") { onTogglePin() }
        }
    }
}
