import AppKit
import DexBarCore
import SwiftUI

@main
struct DexBarApp: App {
    @NSApplicationDelegateAdaptor(DexBarAppDelegate.self) private var appDelegate
    @State private var store: DexStore

    init() {
        let initialStore = DexStore()
        _store = State(initialValue: initialStore)
        appDelegate.store = initialStore
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverRootView(store: store)
        } label: {
            MenuBarIconView(
                state: MenuBarIconState.resolve(
                    isConnected: store.device != nil,
                    usbTetheringStatus: store.usbTetheringStatus
                )
            )
        }
        .menuBarExtraStyle(.window)

        Window("设置", id: "settings") {
            SettingsView(store: store)
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentSize)

        Window("文件传输", id: "file-transfer") {
            FileTransferView(store: store, fileStore: store.fileTransferStore)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 840, height: 560)
    }
}

private struct MenuBarIconView: View {
    let state: MenuBarIconState

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: state.symbolName)
                .font(.system(size: 14, weight: .regular))
                .opacity(state == .disconnected ? 0.45 : 1.0)

            if state != .disconnected {
                Circle()
                    .fill(Color.green)
                    .frame(width: 5, height: 5)
                    .offset(x: state == .sharingNetwork ? 1 : 2, y: -1)
            }
        }
        .frame(width: state == .sharingNetwork ? 24 : 20, height: 18)
        .accessibilityLabel(state.accessibilityLabel)
    }
}

@MainActor
final class DexBarAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: DexStore?
    private var isConfirmingTermination = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        let activeCount = store.fileTransferStore.activeTaskCount

        if activeCount > 0 {
            guard !isConfirmingTermination else { return .terminateCancel }
            isConfirmingTermination = true

            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "当前有 \(activeCount) 个文件正在传输"
            alert.informativeText = "退出 DexBar 将中断未完成的传输，并清理未完成的本地下载残留文件。"
            alert.addButton(withTitle: "继续传输")
            alert.addButton(withTitle: "中断并退出")

            let response = alert.runModal()
            isConfirmingTermination = false
            guard response == .alertSecondButtonReturn else {
                return .terminateCancel
            }
        }

        Task { @MainActor in
            await store.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
