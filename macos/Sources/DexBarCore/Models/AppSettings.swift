import Foundation

public struct AppSettings: Equatable, Sendable {
    public var cjkEnabled: Bool
    public var muteAudio: Bool
    public var dpi: Int?
    public var restartOnLaunch: Bool
    public var keepAppOnClose: Bool

    public init(
        cjkEnabled: Bool = true,
        muteAudio: Bool = false,
        dpi: Int? = 560,
        restartOnLaunch: Bool = true,
        keepAppOnClose: Bool = false
    ) {
        self.cjkEnabled = cjkEnabled
        self.muteAudio = muteAudio
        self.dpi = dpi
        self.restartOnLaunch = restartOnLaunch
        self.keepAppOnClose = keepAppOnClose
    }
}

public struct GuiState: Codable, Equatable, Sendable {
    public var pinnedPackages: [String]
    public var customNames: [String: String]

    public init(
        pinnedPackages: [String] = [],
        customNames: [String: String] = [:]
    ) {
        self.pinnedPackages = pinnedPackages
        self.customNames = customNames
    }
}
