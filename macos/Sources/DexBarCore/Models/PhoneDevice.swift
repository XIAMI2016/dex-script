import Foundation

public enum DeviceTransport: String, Codable, Sendable, Equatable {
    case usb = "USB"
    case wifi = "Wi-Fi"
}

public struct PhoneDevice: Equatable, Sendable {
    public let serial: String
    public let modelName: String
    public let transport: DeviceTransport
    public var batteryLevel: Int?
    public let oneUIVersion: String?
    public var isScreenOn: Bool
    public var isSystemAwake: Bool

    public init(
        serial: String,
        modelName: String,
        transport: DeviceTransport,
        batteryLevel: Int? = nil,
        oneUIVersion: String? = nil,
        isScreenOn: Bool = true,
        isSystemAwake: Bool = true
    ) {
        self.serial = serial
        self.modelName = modelName
        self.transport = transport
        self.batteryLevel = batteryLevel
        self.oneUIVersion = oneUIVersion
        self.isScreenOn = isScreenOn
        self.isSystemAwake = isSystemAwake
    }
}
