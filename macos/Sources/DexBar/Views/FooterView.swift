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

    var body: some View {
        let layout = store.settings.homeLayout
        HStack(spacing: 8) {
            if layout.showCjkToggle {
                HStack(spacing: 4) {
                    Text("CJK")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Toggle("", isOn: cjkBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
                .help("中文输入法模式（开启后使用手机输入法打字，Mac 保持 ABC）")
            }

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
