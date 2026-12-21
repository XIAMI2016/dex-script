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
                    usbTetheringStatus: store.usbTetheringStatus,
                    phoneNetworkType: store.sharedPhoneNetworkType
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
        Image(nsImage: MenuBarIconRenderer.image(for: state))
            .accessibilityLabel(state.accessibilityLabel)
    }
}

private enum MenuBarIconRenderer {
    @MainActor private static var cache: [MenuBarIconState: NSImage] = [:]

    @MainActor
    static func image(for state: MenuBarIconState) -> NSImage {
        if let cached = cache[state] {
            return cached
        }
        let rendered = render(state: state)
        cache[state] = rendered
        return rendered
    }

    private static func render(state: MenuBarIconState) -> NSImage {
        let canvasSize = NSSize(width: 20, height: 18)
        let alpha: CGFloat = state == .disconnected ? 0.40 : 1.0

        let image = NSImage(size: canvasSize, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            let fg = NSColor.black.withAlphaComponent(alpha)
            fg.setStroke()
            fg.setFill()

            // 1. Phone body outline
            let phoneRect = NSRect(x: 2.5, y: 1.6, width: 10.4, height: 14.8)
            let phonePath = NSBezierPath(roundedRect: phoneRect, xRadius: 2.2, yRadius: 2.2)
            phonePath.lineWidth = 1.35
            phonePath.stroke()

            // Top speaker bar
            let speakerPath = NSBezierPath(
                roundedRect: NSRect(x: 6.1, y: 3.3, width: 3.2, height: 1.0),
                xRadius: 0.5,
                yRadius: 0.5
            )
            speakerPath.fill()

            // Bottom home indicator
            NSColor.black.withAlphaComponent(alpha * 0.8).setFill()
            let homePath = NSBezierPath(
                roundedRect: NSRect(x: 6.0, y: 14.0, width: 3.4, height: 0.95),
                xRadius: 0.45,
                yRadius: 0.45
            )
            homePath.fill()

            // 2. Bottom-right knocked-out badge when sharing network
            if case .sharingNetwork(let networkType) = state {
                ctx.saveGState()
                ctx.setBlendMode(.clear)
                NSColor.black.setFill()
                switch networkType {
                case .wifi:
                    let cutout = NSBezierPath(
                        ovalIn: NSRect(x: 13.6 - 5.3, y: 13.0 - 5.3, width: 10.6, height: 10.6)
                    )
                    cutout.fill()
                case .cellular, .ethernet, .unknown:
                    let cutout = NSBezierPath(
                        roundedRect: NSRect(x: 8.8, y: 8.6, width: 10.5, height: 8.8),
                        xRadius: 2.2,
                        yRadius: 2.2
                    )
                    cutout.fill()
                }
                ctx.restoreGState()

                NSColor.black.setStroke()
                NSColor.black.setFill()

                switch networkType {
                case .wifi:
                    drawWifiBadge(in: ctx)
                case .cellular:
                    drawCellularBadge()
                case .ethernet:
                    drawEthernetBadge()
                case .unknown:
                    drawRadioWaveBadge(in: ctx)
                }
            }

            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawWifiBadge(in ctx: CGContext) {
        let center = CGPoint(x: 13.6, y: 15.2)
        let startAngle = -CGFloat.pi * 0.76
        let endAngle = -CGFloat.pi * 0.24

        ctx.saveGState()
        ctx.setLineWidth(1.35)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor.black.cgColor)

        ctx.beginPath()
        ctx.addArc(center: center, radius: 5.1, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        ctx.strokePath()

        ctx.beginPath()
        ctx.addArc(center: center, radius: 2.8, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()

        let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 1.05, y: center.y - 1.05, width: 2.1, height: 2.1))
        dot.fill()
    }

    private static func drawCellularBadge() {
        let bars: [NSRect] = [
            NSRect(x: 10.2, y: 13.7, width: 1.65, height: 2.6),
            NSRect(x: 12.7, y: 11.9, width: 1.65, height: 4.4),
            NSRect(x: 15.2, y: 9.8, width: 1.65, height: 6.5)
        ]
        for rect in bars {
            NSBezierPath(roundedRect: rect, xRadius: 0.6, yRadius: 0.6).fill()
        }
    }

    private static func drawEthernetBadge() {
        // Compact RJ45-like plug icon in bottom-right corner
        let plugBody = NSBezierPath(
            roundedRect: NSRect(x: 10.4, y: 10.0, width: 6.4, height: 4.6),
            xRadius: 1.0,
            yRadius: 1.0
        )
        plugBody.lineWidth = 1.25
        plugBody.stroke()

        let stem = NSBezierPath(
            roundedRect: NSRect(x: 12.9, y: 14.5, width: 1.4, height: 2.1),
            xRadius: 0.5,
            yRadius: 0.5
        )
        stem.fill()

        for x in [12.0, 13.6, 15.2] {
            let pin = NSBezierPath(rect: NSRect(x: x - 0.35, y: 10.7, width: 0.7, height: 1.6))
            pin.fill()
        }
    }

    private static func drawRadioWaveBadge(in ctx: CGContext) {
        let center = CGPoint(x: 13.6, y: 13.1)
        ctx.saveGState()
        ctx.setLineWidth(1.25)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor.black.cgColor)

        // Left & right wave arcs
        for r: CGFloat in [2.3, 4.1] {
            ctx.beginPath()
            ctx.addArc(center: center, radius: r, startAngle: CGFloat.pi * 0.72, endAngle: CGFloat.pi * 1.28, clockwise: false)
            ctx.strokePath()

            ctx.beginPath()
            ctx.addArc(center: center, radius: r, startAngle: -CGFloat.pi * 0.28, endAngle: CGFloat.pi * 0.28, clockwise: false)
            ctx.strokePath()
        }
        ctx.restoreGState()

        let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 0.9, y: center.y - 0.9, width: 1.8, height: 1.8))
        dot.fill()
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
