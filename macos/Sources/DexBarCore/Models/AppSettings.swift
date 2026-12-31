import Foundation

public enum PerformancePreset: String, Codable, CaseIterable, Sendable {
    case powerSaver
    case balanced
    case smooth
    case custom

    public var displayName: String {
        switch self {
        case .powerSaver: return "省电"
        case .balanced: return "均衡"
        case .smooth: return "流畅"
        case .custom: return "自定义"
        }
    }

    public var defaultFps: Int? {
        switch self {
        case .powerSaver: return 30
        case .balanced: return 45
        case .smooth: return 60
        case .custom: return nil
        }
    }

    public var defaultUsbBitrateMbps: Int? {
        switch self {
        case .powerSaver: return 4
        case .balanced: return 8
        case .smooth: return 12
        case .custom: return nil
        }
    }

    public var defaultWifiBitrateMbps: Int? {
        switch self {
        case .powerSaver: return 3
        case .balanced: return 5
        case .smooth: return 6
        case .custom: return nil
        }
    }

    /// Maximum long-edge encoding dimension for portrait single-app and Mirror modes.
    /// Avoids encoding native 2K/QHD+ (e.g. 1440×3120) when displayed in a compact Mac window.
    public var defaultMaxSize: Int? {
        switch self {
        case .powerSaver: return 1280
        case .balanced: return 1600
        case .smooth: return nil
        case .custom: return nil
        }
    }
}

public enum LandscapeResolution: String, Codable, CaseIterable, Sendable {
    case hd720 = "1280x720/200"
    case fhd1080 = "1920x1080/240"

    public var displayName: String {
        switch self {
        case .hd720: return "1280×720"
        case .fhd1080: return "1920×1080"
        }
    }
}

public enum DexResolution: String, Codable, CaseIterable, Sendable {
    case hd900 = "1600x900/160"
    case fhd1080 = "1920x1080/160"

    public var displayName: String {
        switch self {
        case .hd900: return "1600×900"
        case .fhd1080: return "1920×1080"
        }
    }

    public var sizePart: String {
        switch self {
        case .hd900: return "1600x900"
        case .fhd1080: return "1920x1080"
        }
    }

    public var dpiPart: String { "160" }
}

public enum ClipboardSyncMode: String, Codable, CaseIterable, Sendable {
    case bidirectional
    case phoneToMac
    case macToPhone
    case disabled

    public var displayName: String {
        switch self {
        case .bidirectional: return "双向同步"
        case .phoneToMac: return "仅手机 → Mac"
        case .macToPhone: return "仅 Mac → 手机"
        case .disabled: return "关闭"
        }
    }

    public var syncsPhoneToMac: Bool {
        self == .bidirectional || self == .phoneToMac
    }

    public var syncsMacToPhone: Bool {
        self == .bidirectional || self == .macToPhone
    }
}

public struct HomeLayoutSettings: Codable, Equatable, Sendable {
    public var showPerformanceStrip: Bool
    public var showCpu: Bool
    public var showMemory: Bool
    public var showTemperature: Bool
    public var showNetworkTraffic: Bool
    public var showUsbTetheringButton: Bool
    public var showFileTransferButton: Bool
    public var showMirrorButton: Bool
    public var showDexButton: Bool
    public var showSleepToggle: Bool
    public var showScreenPowerButton: Bool
    public var showLandscapeToggle: Bool
    public var showScreenshotButton: Bool
    public var showPinnedApps: Bool

    public init(
        showPerformanceStrip: Bool = true,
        showCpu: Bool = true,
        showMemory: Bool = true,
        showTemperature: Bool = true,
        showNetworkTraffic: Bool = true,
        showUsbTetheringButton: Bool = true,
        showFileTransferButton: Bool = true,
        showMirrorButton: Bool = true,
        showDexButton: Bool = true,
        showSleepToggle: Bool = true,
        showScreenPowerButton: Bool = true,
        showLandscapeToggle: Bool = true,
        showScreenshotButton: Bool = true,
        showPinnedApps: Bool = true
    ) {
        self.showPerformanceStrip = showPerformanceStrip
        self.showCpu = showCpu
        self.showMemory = showMemory
        self.showTemperature = showTemperature
        self.showNetworkTraffic = showNetworkTraffic
        self.showUsbTetheringButton = showUsbTetheringButton
        self.showFileTransferButton = showFileTransferButton
        self.showMirrorButton = showMirrorButton
        self.showDexButton = showDexButton
        self.showSleepToggle = showSleepToggle
        self.showScreenPowerButton = showScreenPowerButton
        self.showLandscapeToggle = showLandscapeToggle
        self.showScreenshotButton = showScreenshotButton
        self.showPinnedApps = showPinnedApps
    }

    public var hasVisibleMetrics: Bool {
        showPerformanceStrip && (showCpu || showMemory || showTemperature)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showPerformanceStrip = try c.decodeIfPresent(Bool.self, forKey: .showPerformanceStrip) ?? true
        showCpu = try c.decodeIfPresent(Bool.self, forKey: .showCpu) ?? true
        showMemory = try c.decodeIfPresent(Bool.self, forKey: .showMemory) ?? true
        showTemperature = try c.decodeIfPresent(Bool.self, forKey: .showTemperature) ?? true
        showNetworkTraffic = try c.decodeIfPresent(Bool.self, forKey: .showNetworkTraffic) ?? true
        showUsbTetheringButton = try c.decodeIfPresent(Bool.self, forKey: .showUsbTetheringButton) ?? true
        showFileTransferButton = try c.decodeIfPresent(Bool.self, forKey: .showFileTransferButton) ?? true
        showMirrorButton = try c.decodeIfPresent(Bool.self, forKey: .showMirrorButton) ?? true
        showDexButton = try c.decodeIfPresent(Bool.self, forKey: .showDexButton) ?? true
        showSleepToggle = try c.decodeIfPresent(Bool.self, forKey: .showSleepToggle) ?? true
        showScreenPowerButton = try c.decodeIfPresent(Bool.self, forKey: .showScreenPowerButton) ?? true
        showLandscapeToggle = try c.decodeIfPresent(Bool.self, forKey: .showLandscapeToggle) ?? true
        showScreenshotButton = try c.decodeIfPresent(Bool.self, forKey: .showScreenshotButton) ?? true
        showPinnedApps = try c.decodeIfPresent(Bool.self, forKey: .showPinnedApps) ?? true
    }
}

public enum AppCloseBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case closeUIOnly = "close_ui_only"
    case moveToPhone = "move_to_phone"
    case forceStop = "force_stop"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .closeUIOnly: return "仅关闭界面"
        case .moveToPhone: return "移回手机"
        case .forceStop: return "强行停止"
        }
    }

    public var subtitle: String {
        switch self {
        case .closeUIOnly: return "仅关闭虚拟屏界面，保留后台服务与 VPN，交由手机系统自行管理后台"
        case .moveToPhone: return "关闭 Mac 窗口后，将应用界面移回手机主屏继续使用"
        case .forceStop: return "执行 am force-stop 彻底杀死应用进程及后台服务"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var muteAudio: Bool
    public var dpi: Int?
    public var restartOnLaunch: Bool
    public var appCloseBehavior: AppCloseBehavior

    public var performancePreset: PerformancePreset
    public var maxFps: Int
    public var usbBitrateMbps: Int
    public var wifiBitrateMbps: Int
    public var landscapeResolution: LandscapeResolution
    public var dexResolution: DexResolution

    public var singleInstance: Bool
    public var dockAppIcon: Bool
    public var autoSwitchAsciiInput: Bool
    public var clipboardSyncMode: ClipboardSyncMode
    public var smsNotificationEnabled: Bool
    public var autoUsbTethering: Bool
    public var usbTetheringUsePhoneVpn: Bool
    public var autoConfigureSystemProxy: Bool
    public var usbProxyPort: Int
    public var stayAwake: Bool
    public var refreshIntervalSeconds: Int
    public var homeLayout: HomeLayoutSettings

    /// Whether scrcpy should pass `--no-vd-destroy-content` so closing the window moves the UI back to the phone.
    public var keepAppOnClose: Bool {
        get { appCloseBehavior == .moveToPhone }
        set {
            if newValue {
                appCloseBehavior = .moveToPhone
            } else if appCloseBehavior == .moveToPhone {
                appCloseBehavior = .closeUIOnly
            }
        }
    }

    /// Whether DexBar should run `am force-stop <pkg>` after closing the scrcpy window.
    public var shouldForceStopOnClose: Bool {
        appCloseBehavior == .forceStop
    }

    public init(
        muteAudio: Bool = false,
        dpi: Int? = 560,
        restartOnLaunch: Bool = true,
        keepAppOnClose: Bool = false,
        appCloseBehavior: AppCloseBehavior? = nil,
        performancePreset: PerformancePreset = .balanced,
        maxFps: Int = 45,
        usbBitrateMbps: Int = 8,
        wifiBitrateMbps: Int = 5,
        landscapeResolution: LandscapeResolution = .fhd1080,
        dexResolution: DexResolution = .fhd1080,
        singleInstance: Bool = true,
        dockAppIcon: Bool = true,
        autoSwitchAsciiInput: Bool = true,
        clipboardSyncMode: ClipboardSyncMode = .bidirectional,
        smsNotificationEnabled: Bool = true,
        autoUsbTethering: Bool = false,
        usbTetheringUsePhoneVpn: Bool = true,
        autoConfigureSystemProxy: Bool = true,
        usbProxyPort: Int = 10808,
        stayAwake: Bool = false,
        refreshIntervalSeconds: Int = 5,
        homeLayout: HomeLayoutSettings = HomeLayoutSettings()
    ) {
        self.muteAudio = muteAudio
        self.dpi = dpi
        self.restartOnLaunch = restartOnLaunch
        self.appCloseBehavior = appCloseBehavior ?? (keepAppOnClose ? .moveToPhone : .closeUIOnly)
        self.performancePreset = performancePreset
        self.maxFps = maxFps
        self.usbBitrateMbps = usbBitrateMbps
        self.wifiBitrateMbps = wifiBitrateMbps
        self.landscapeResolution = landscapeResolution
        self.dexResolution = dexResolution
        self.singleInstance = singleInstance
        self.dockAppIcon = dockAppIcon
        self.autoSwitchAsciiInput = autoSwitchAsciiInput
        self.clipboardSyncMode = clipboardSyncMode
        self.smsNotificationEnabled = smsNotificationEnabled
        self.autoUsbTethering = autoUsbTethering
        self.usbTetheringUsePhoneVpn = usbTetheringUsePhoneVpn
        self.autoConfigureSystemProxy = autoConfigureSystemProxy
        self.usbProxyPort = usbProxyPort
        self.stayAwake = stayAwake
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.homeLayout = homeLayout
    }

    public mutating func applyPreset(_ preset: PerformancePreset) {
        performancePreset = preset
        if let fps = preset.defaultFps {
            maxFps = fps
        }
        if let usb = preset.defaultUsbBitrateMbps {
            usbBitrateMbps = usb
        }
        if let wifi = preset.defaultWifiBitrateMbps {
            wifiBitrateMbps = wifi
        }
    }

    public func effectiveBitrateMbps(for transport: DeviceTransport) -> Int {
        switch transport {
        case .usb: return max(1, usbBitrateMbps)
        case .wifi: return max(1, wifiBitrateMbps)
        }
    }

    public var effectiveMaxSize: Int? {
        performancePreset.defaultMaxSize
    }

    public var effectiveAudioBitrate: String? {
        performancePreset == .powerSaver ? "64K" : nil
    }

    private enum CodingKeys: String, CodingKey {
        case muteAudio, dpi, restartOnLaunch, appCloseBehavior, keepAppOnClose
        case performancePreset, maxFps, usbBitrateMbps, wifiBitrateMbps
        case landscapeResolution, dexResolution
        case singleInstance, dockAppIcon, autoSwitchAsciiInput, clipboardSyncMode, smsNotificationEnabled
        case autoUsbTethering, usbTetheringUsePhoneVpn, autoConfigureSystemProxy, usbProxyPort
        case stayAwake, refreshIntervalSeconds, homeLayout
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        muteAudio = try c.decodeIfPresent(Bool.self, forKey: .muteAudio) ?? false
        dpi = try c.decodeIfPresent(Int.self, forKey: .dpi) ?? 560
        restartOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .restartOnLaunch) ?? true
        if let decodedBehavior = try c.decodeIfPresent(AppCloseBehavior.self, forKey: .appCloseBehavior) {
            appCloseBehavior = decodedBehavior
        } else {
            let legacyKeep = try c.decodeIfPresent(Bool.self, forKey: .keepAppOnClose) ?? false
            appCloseBehavior = legacyKeep ? .moveToPhone : .closeUIOnly
        }
        performancePreset = try c.decodeIfPresent(PerformancePreset.self, forKey: .performancePreset) ?? .balanced
        maxFps = try c.decodeIfPresent(Int.self, forKey: .maxFps) ?? 45
        usbBitrateMbps = try c.decodeIfPresent(Int.self, forKey: .usbBitrateMbps) ?? 8
        wifiBitrateMbps = try c.decodeIfPresent(Int.self, forKey: .wifiBitrateMbps) ?? 5
        landscapeResolution = try c.decodeIfPresent(LandscapeResolution.self, forKey: .landscapeResolution) ?? .fhd1080
        dexResolution = try c.decodeIfPresent(DexResolution.self, forKey: .dexResolution) ?? .fhd1080
        singleInstance = try c.decodeIfPresent(Bool.self, forKey: .singleInstance) ?? true
        dockAppIcon = try c.decodeIfPresent(Bool.self, forKey: .dockAppIcon) ?? true
        autoSwitchAsciiInput = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchAsciiInput) ?? true
        clipboardSyncMode = try c.decodeIfPresent(ClipboardSyncMode.self, forKey: .clipboardSyncMode) ?? .bidirectional
        smsNotificationEnabled = try c.decodeIfPresent(Bool.self, forKey: .smsNotificationEnabled) ?? true
        autoUsbTethering = try c.decodeIfPresent(Bool.self, forKey: .autoUsbTethering) ?? false
        usbTetheringUsePhoneVpn = try c.decodeIfPresent(Bool.self, forKey: .usbTetheringUsePhoneVpn) ?? true
        autoConfigureSystemProxy = try c.decodeIfPresent(Bool.self, forKey: .autoConfigureSystemProxy) ?? true
        usbProxyPort = try c.decodeIfPresent(Int.self, forKey: .usbProxyPort) ?? 10808
        stayAwake = try c.decodeIfPresent(Bool.self, forKey: .stayAwake) ?? false
        refreshIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshIntervalSeconds) ?? 5
        homeLayout = try c.decodeIfPresent(HomeLayoutSettings.self, forKey: .homeLayout) ?? HomeLayoutSettings()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(muteAudio, forKey: .muteAudio)
        try c.encodeIfPresent(dpi, forKey: .dpi)
        try c.encode(restartOnLaunch, forKey: .restartOnLaunch)
        try c.encode(appCloseBehavior, forKey: .appCloseBehavior)
        try c.encode(keepAppOnClose, forKey: .keepAppOnClose)
        try c.encode(performancePreset, forKey: .performancePreset)
        try c.encode(maxFps, forKey: .maxFps)
        try c.encode(usbBitrateMbps, forKey: .usbBitrateMbps)
        try c.encode(wifiBitrateMbps, forKey: .wifiBitrateMbps)
        try c.encode(landscapeResolution, forKey: .landscapeResolution)
        try c.encode(dexResolution, forKey: .dexResolution)
        try c.encode(singleInstance, forKey: .singleInstance)
        try c.encode(dockAppIcon, forKey: .dockAppIcon)
        try c.encode(autoSwitchAsciiInput, forKey: .autoSwitchAsciiInput)
        try c.encode(clipboardSyncMode, forKey: .clipboardSyncMode)
        try c.encode(smsNotificationEnabled, forKey: .smsNotificationEnabled)
        try c.encode(autoUsbTethering, forKey: .autoUsbTethering)
        try c.encode(usbTetheringUsePhoneVpn, forKey: .usbTetheringUsePhoneVpn)
        try c.encode(autoConfigureSystemProxy, forKey: .autoConfigureSystemProxy)
        try c.encode(usbProxyPort, forKey: .usbProxyPort)
        try c.encode(stayAwake, forKey: .stayAwake)
        try c.encode(refreshIntervalSeconds, forKey: .refreshIntervalSeconds)
        try c.encode(homeLayout, forKey: .homeLayout)
    }
}

public struct GuiState: Codable, Equatable, Sendable {
    public static let maxPinnedCount = 10

    public var pinnedPackages: [String]
    public var customNames: [String: String]
    public var settings: AppSettings?

    public init(
        pinnedPackages: [String] = [],
        customNames: [String: String] = [:],
        settings: AppSettings? = nil
    ) {
        self.pinnedPackages = pinnedPackages
        self.customNames = customNames
        self.settings = settings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pinnedPackages = try c.decodeIfPresent([String].self, forKey: .pinnedPackages) ?? []
        customNames = try c.decodeIfPresent([String: String].self, forKey: .customNames) ?? [:]
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings)
    }
}
