import AppKit
import SwiftUI

/// Displays a brief, non-activating HUD toast near the top-center of the screen
/// so screenshot completion or failure is immediately visible even when the menu bar popover is closed.
@MainActor
enum ScreenshotToastHUD {
    private static var panel: NSPanel?
    private static var dismissTask: Task<Void, Never>?

    static func show(title: String, subtitle: String? = nil, isError: Bool = false) {
        dismissTask?.cancel()

        let toastView = ScreenshotToastView(title: title, subtitle: subtitle, isError: isError)
        let hosting = NSHostingView(rootView: toastView)
        let fitSize = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: fitSize)

        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            p = NSPanel(
                contentRect: NSRect(origin: .zero, size: fitSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel = p
        }

        p.contentView = hosting
        p.setContentSize(fitSize)

        let screen = NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            let x = round(visible.midX - fitSize.width / 2)
            let y = round(visible.maxY - fitSize.height - 20)
            p.setFrameOrigin(NSPoint(x: x, y: y))
        }

        p.alphaValue = 1.0
        p.orderFrontRegardless()

        dismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            guard !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                p.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in
                    p.orderOut(nil)
                }
            }
        }
    }
}

private struct ScreenshotToastView: View {
    let title: String
    let subtitle: String?
    let isError: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isError ? Color.orange : Color.green)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                )
        )
    }
}
