import AppKit
import SwiftUI

@main
struct DexBarApp: App {
    @State private var store = DexStore()

    var body: some Scene {
        MenuBarExtra {
            PopoverRootView(store: store)
        } label: {
            MenuBarIconView(isConnected: store.device != nil)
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
    let isConnected: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: "iphone")
                .font(.system(size: 14, weight: .regular))
                .opacity(isConnected ? 1.0 : 0.45)

            if isConnected {
                Circle()
                    .fill(Color.green)
                    .frame(width: 5, height: 5)
                    .offset(x: 2, y: -1)
            }
        }
        .frame(width: 20, height: 18)
    }
}
