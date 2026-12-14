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

public enum MenuBarIconState: Equatable, Sendable {
    case disconnected
    case connected
    case sharingNetwork

    public static func resolve(isConnected: Bool, usbTetheringStatus: UsbProxyStatus) -> MenuBarIconState {
        guard isConnected else { return .disconnected }
        return usbTetheringStatus.isActive ? .sharingNetwork : .connected
    }

    public var symbolName: String {
        switch self {
        case .disconnected, .connected:
            return "iphone"
        case .sharingNetwork:
            return "iphone.radiowaves.left.and.right"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .disconnected:
            return "DexBar：未连接手机"
        case .connected:
            return "DexBar：已连接手机"
        case .sharingNetwork:
            return "DexBar：已连接手机并正在共享网络"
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
