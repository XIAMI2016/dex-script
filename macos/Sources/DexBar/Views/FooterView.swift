import AppKit
import DexBarCore
import SwiftUI

struct FooterView: View {
    let store: DexStore

    private var sleepBinding: Binding<Bool> {
        Binding(
            get: { store.isSystemAsleep },
            set: { store.setSystemAsleep($0) }
        )
    }

    private var screenOffBinding: Binding<Bool> {
        Binding(
            get: { !(store.device?.isScreenOn ?? true) },
            set: { screenOff in store.setScreenOn(!screenOff) }
        )
    }

    private var forceLandscapeBinding: Binding<Bool> {
        Binding(
            get: { store.isForceLandscapeEnabled },
            set: { store.setForceLandscape($0) }
        )
    }

    var body: some View {
        let layout = store.settings.homeLayout
        HStack(spacing: 8) {
            if layout.showSleepToggle {
                HStack(spacing: 4) {
                    Text("息屏")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Toggle("", isOn: sleepBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .disabled(store.device == nil || store.isTogglingSleep)
                }
                .help("让手机进入系统休眠（深度省电降温）")
            }

            if layout.showScreenPowerButton {
                HStack(spacing: 4) {
                    Text("关屏")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Toggle("", isOn: screenOffBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .disabled(store.device == nil || store.isTogglingScreen)
                }
                .help("关闭手机物理屏幕（同 scrcpy Cmd+O，保持投屏与系统唤醒；关闭开关即亮屏）")
            }

            if layout.showLandscapeToggle {
                HStack(spacing: 4) {
                    Text("横屏")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Toggle("", isOn: forceLandscapeBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .disabled(store.device == nil || store.isTogglingLandscape)
                }
                .help("强制横屏模式（忽略应用竖屏锁定并同步已开应用）；关闭则为自动跟随旋转模式")
            }

            if layout.showScreenshotButton {
                Menu {
                    Button("框选截屏 → 手机") {
                        store.captureMacScreenshotToPhone(mode: .selection)
                    }
                    Button("窗口截屏 → 手机") {
                        store.captureMacScreenshotToPhone(mode: .window)
                    }
                    Button("全屏截屏 → 手机") {
                        store.captureMacScreenshotToPhone(mode: .fullScreen)
                    }
                } label: {
                    Group {
                        if store.isCapturingScreenshot {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(store.device == nil || store.isCapturingScreenshot)
                .help("截屏发送到手机 Download/dexbar/screenshots（支持框选 / 窗口 / 全屏）")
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
                NSApplication.shared.terminate(nil)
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
