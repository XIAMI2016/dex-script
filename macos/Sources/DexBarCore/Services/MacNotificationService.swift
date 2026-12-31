import AppKit
import Foundation
@preconcurrency import UserNotifications

public enum MacNotificationAuthStatus: Equatable, Sendable {
    case unknown
    case authorized
    case denied
    case unsupported
}

/// Manages macOS UserNotifications for incoming phone SMS alerts and click-to-open handling.
@MainActor
public final class MacNotificationService: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let smsPackageUserInfoKey = "smsPackageName"
    private nonisolated static let smsIdUserInfoKey = "smsId"
    private nonisolated static let smsCategoryIdentifier = "dexbar.sms.incoming"
    private nonisolated static let openSmsActionIdentifier = "dexbar.sms.open"

    public var onOpenSmsApp: ((String?) -> Void)?
    public private(set) var authorizationStatus: MacNotificationAuthStatus = .unknown

    private var isConfigured = false

    public static var isSupportedBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public override init() {
        super.init()
        if !Self.isSupportedBundle {
            authorizationStatus = .unsupported
        }
    }

    public func configureIfSupported() {
        guard Self.isSupportedBundle else {
            authorizationStatus = .unsupported
            return
        }
        guard !isConfigured else { return }
        isConfigured = true

        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let openAction = UNNotificationAction(
            identifier: Self.openSmsActionIdentifier,
            title: "打开短信应用",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: Self.smsCategoryIdentifier,
            actions: [openAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    @discardableResult
    public func refreshAuthorizationStatus() async -> MacNotificationAuthStatus {
        guard Self.isSupportedBundle else {
            authorizationStatus = .unsupported
            return .unsupported
        }
        configureIfSupported()
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            authorizationStatus = .authorized
        case .denied:
            authorizationStatus = .denied
        case .notDetermined:
            authorizationStatus = .unknown
        @unknown default:
            authorizationStatus = .unknown
        }
        return authorizationStatus
    }

    @discardableResult
    public func requestAuthorizationIfNeeded() async -> Bool {
        guard Self.isSupportedBundle else {
            authorizationStatus = .unsupported
            return false
        }
        configureIfSupported()

        let current = await refreshAuthorizationStatus()
        if current == .authorized { return true }
        if current == .denied { return false }

        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
            authorizationStatus = granted ? .authorized : .denied
            return granted
        } catch {
            _ = await refreshAuthorizationStatus()
            return authorizationStatus == .authorized
        }
    }

    @discardableResult
    public func deliverStatusNotification(title: String, body: String) async -> Bool {
        guard await requestAuthorizationIfNeeded() else { return false }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let identifier = "dexbar.status.\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func deliverSmsNotification(_ message: SmsMessage) async -> Bool {
        guard await requestAuthorizationIfNeeded() else { return false }

        let content = UNMutableNotificationContent()
        content.title = message.notificationTitle
        content.body = message.notificationBody
        content.sound = .default
        content.categoryIdentifier = Self.smsCategoryIdentifier
        content.userInfo = [
            Self.smsPackageUserInfoKey: message.smsPackageName,
            Self.smsIdUserInfoKey: message.id
        ]

        let identifier = "dexbar.sms.\(message.id)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func deliverTestSmsNotification(packageName: String) async -> Bool {
        let testMsg = SmsMessage(
            id: Int64(Date().timeIntervalSince1970 * 1000),
            sender: "测试短信",
            body: "点击此通知即可在 Mac 上直接打开手机短信应用查看",
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            smsPackageName: packageName
        )
        return await deliverSmsNotification(testMsg)
    }

    public func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionId = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let packageName = userInfo[Self.smsPackageUserInfoKey] as? String

        if actionId == UNNotificationDefaultActionIdentifier || actionId == Self.openSmsActionIdentifier {
            Task { @MainActor [weak self] in
                self?.onOpenSmsApp?(packageName)
            }
        }
        completionHandler()
    }
}
