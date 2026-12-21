import Foundation

public enum UsbProxyStatus: Equatable, Sendable {
    case inactive
    case starting
    case active(localPort: Int, usePhoneVpn: Bool, systemProxyApplied: Bool, configuredServices: [String])

    public var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    public var isStarting: Bool {
        if case .starting = self { return true }
        return false
    }
}

public enum PhoneNetworkType: String, Equatable, Hashable, Sendable {
    case unknown
    case wifi
    case cellular
    case ethernet

    public static func parse(proxyValue: String) -> PhoneNetworkType {
        switch proxyValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "wifi":
            return .wifi
        case "cellular":
            return .cellular
        case "ethernet":
            return .ethernet
        default:
            return .unknown
        }
    }

    public var displayName: String {
        switch self {
        case .wifi:
            return "Wi-Fi"
        case .cellular:
            return "蜂窝网络"
        case .ethernet:
            return "有线网络"
        case .unknown:
            return "未知网络"
        }
    }
}

public enum MenuBarIconState: Equatable, Hashable, Sendable {
    case disconnected
    case connected
    case sharingNetwork(PhoneNetworkType)

    public static func resolve(
        isConnected: Bool,
        usbTetheringStatus: UsbProxyStatus,
        phoneNetworkType: PhoneNetworkType = .unknown
    ) -> MenuBarIconState {
        guard isConnected else { return .disconnected }
        return usbTetheringStatus.isActive ? .sharingNetwork(phoneNetworkType) : .connected
    }

    public var isSharingNetwork: Bool {
        if case .sharingNetwork = self { return true }
        return false
    }

    public var symbolName: String {
        switch self {
        case .disconnected, .connected:
            return "iphone"
        case .sharingNetwork(let networkType):
            switch networkType {
            case .wifi, .cellular, .ethernet:
                return "iphone"
            case .unknown:
                return "iphone.radiowaves.left.and.right"
            }
        }
    }

    public var networkBadgeSymbolName: String? {
        guard case .sharingNetwork(let networkType) = self else { return nil }
        switch networkType {
        case .wifi:
            return "wifi"
        case .cellular:
            return "cellularbars"
        case .ethernet:
            return "cable.connector"
        case .unknown:
            return nil
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .disconnected:
            return "DexBar：未连接手机"
        case .connected:
            return "DexBar：已连接手机"
        case .sharingNetwork(let networkType):
            switch networkType {
            case .wifi:
                return "DexBar：已连接手机并正在共享网络（Wi-Fi）"
            case .cellular:
                return "DexBar：已连接手机并正在共享网络（蜂窝网络）"
            case .ethernet:
                return "DexBar：已连接手机并正在共享网络（有线网络）"
            case .unknown:
                return "DexBar：已连接手机并正在共享网络"
            }
        }
    }
}

public struct MacProxyEndpoint: Equatable, Sendable {
    public let enabled: Bool
    public let server: String
    public let port: Int

    public init(enabled: Bool, server: String, port: Int) {
        self.enabled = enabled
        self.server = server
        self.port = port
    }
}

public struct MacServiceProxySnapshot: Equatable, Sendable {
    public let serviceName: String
    public let web: MacProxyEndpoint
    public let secureWeb: MacProxyEndpoint
    public let socks: MacProxyEndpoint

    public init(
        serviceName: String,
        web: MacProxyEndpoint,
        secureWeb: MacProxyEndpoint,
        socks: MacProxyEndpoint
    ) {
        self.serviceName = serviceName
        self.web = web
        self.secureWeb = secureWeb
        self.socks = socks
    }
}

public enum UsbTetheringError: LocalizedError, Equatable, Sendable {
    case proxyBinaryMissing
    case pushFailed(String)
    case proxyStartFailed(String)
    case forwardFailed(String)
    case tunnelUnreachable

    public var errorDescription: String? {
        switch self {
        case .proxyBinaryMissing:
            return "未找到手机端代理组件（dexbar-proxy-arm64），请重新编译 DexBar"
        case .pushFailed(let detail):
            return detail.isEmpty ? "推送手机端代理程序失败" : "推送手机端代理程序失败：\(detail)"
        case .proxyStartFailed(let detail):
            return detail.isEmpty ? "手机端代理启动超时或异常退出" : "手机端代理启动失败：\(detail)"
        case .forwardFailed(let detail):
            return detail.isEmpty ? "建立 ADB 端口转发失败" : "建立 ADB 端口转发失败：\(detail)"
        case .tunnelUnreachable:
            return "本地代理隧道未就绪，请检查端口是否被占用"
        }
    }
}
