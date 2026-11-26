import Foundation

public struct CpuSample: Equatable, Sendable {
    public let total: UInt64
    public let idle: UInt64

    public init(total: UInt64, idle: UInt64) {
        self.total = total
        self.idle = idle
    }
}

public struct DeviceMetrics: Equatable, Sendable {
    public let cpuPercent: Int?
    public let memoryUsedMB: Int?
    public let memoryTotalMB: Int?
    public let memoryPercent: Int?
    public let temperatureCelsius: Double?

    public init(
        cpuPercent: Int? = nil,
        memoryUsedMB: Int? = nil,
        memoryTotalMB: Int? = nil,
        memoryPercent: Int? = nil,
        temperatureCelsius: Double? = nil
    ) {
        self.cpuPercent = cpuPercent
        self.memoryUsedMB = memoryUsedMB
        self.memoryTotalMB = memoryTotalMB
        self.memoryPercent = memoryPercent
        self.temperatureCelsius = temperatureCelsius
    }

    public var hasAnyValue: Bool {
        cpuPercent != nil || memoryPercent != nil || temperatureCelsius != nil
    }
}

public struct DevicePollSnapshot: Equatable, Sendable {
    public let isScreenOn: Bool
    public let isSystemAwake: Bool
    public let batteryLevel: Int?
    public let metrics: DeviceMetrics
    public let cpuSample: CpuSample?

    public init(
        isScreenOn: Bool,
        isSystemAwake: Bool,
        batteryLevel: Int?,
        metrics: DeviceMetrics,
        cpuSample: CpuSample?
    ) {
        self.isScreenOn = isScreenOn
        self.isSystemAwake = isSystemAwake
        self.batteryLevel = batteryLevel
        self.metrics = metrics
        self.cpuSample = cpuSample
    }
}
