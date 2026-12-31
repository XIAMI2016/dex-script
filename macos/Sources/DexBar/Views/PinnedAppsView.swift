import DexBarCore
import SwiftUI

struct PinnedAppsView: View {
    let store: DexStore

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("常用 App")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(store.pinnedApps.count)/\(store.maxPinnedCount)")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(store.pinnedApps) { app in
                    PinnedAppTile(
                        app: app,
                        icon: store.icons[app.packageName],
                        isRunning: store.runningPackages.contains(app.packageName),
                        onLaunch: { store.launchApp(app) },
                        onLaunchPortrait: { store.launchApp(app, landscape: false) },
                        onLaunchLandscape: { store.launchApp(app, landscape: true) },
                        onLaunchRestart: { store.launchApp(app, forceRestart: true) },
                        onSendMacScreenshot: { store.captureMacScreenshotAndSend(to: app, mode: .selection) },
                        onSendMacWindowScreenshot: { store.captureMacScreenshotAndSend(to: app, mode: .window) },
                        onStop: { store.stopApp(app.packageName) },
                        onUnpin: { store.togglePin(app.packageName) }
                    )
                    .onAppear {
                        store.requestIconIfNeeded(for: app.packageName)
                    }
                }
            }
        }
    }
}

private struct PinnedAppTile: View {
    let app: PhoneApp
    let icon: NSImage?
    let isRunning: Bool
    let onLaunch: () -> Void
    let onLaunchPortrait: () -> Void
    let onLaunchLandscape: () -> Void
    let onLaunchRestart: () -> Void
    let onSendMacScreenshot: () -> Void
    let onSendMacWindowScreenshot: () -> Void
    let onStop: () -> Void
    let onUnpin: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onLaunch) {
            VStack(spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    AppIconView(app: app, image: icon, size: 42, cornerRadius: 10)
                        .scaleEffect(isHovered ? 1.04 : 1.0)
                        .animation(.easeOut(duration: 0.12), value: isHovered)

                    if isRunning {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 9, height: 9)
                            .overlay(
                                Circle()
                                    .stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)
                            )
                            .offset(x: 2, y: -2)
                    }
                }

                Text(app.displayName)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.06 : 0))
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("竖屏打开") { onLaunchPortrait() }
            Button("横屏打开") { onLaunchLandscape() }
            Button("强制重启打开") { onLaunchRestart() }
            Divider()
            Button("框选截屏发送到此 App") { onSendMacScreenshot() }
            Button("窗口截屏发送到此 App") { onSendMacWindowScreenshot() }
            if isRunning {
                Divider()
                Button("关闭该应用窗口") { onStop() }
            }
            Divider()
            Button("移出常用 App") { onUnpin() }
        }
    }
}
