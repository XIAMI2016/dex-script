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

public struct NetworkTrafficCounters: Codable, Equatable, Sendable {
    public let rxBytes: UInt64
    public let txBytes: UInt64

    public static let zero = NetworkTrafficCounters(rxBytes: 0, txBytes: 0)

    public init(rxBytes: UInt64, txBytes: UInt64) {
        self.rxBytes = rxBytes
        self.txBytes = txBytes
    }

    public var totalBytes: UInt64 {
        rxBytes &+ txBytes
    }

    public func delta(since previous: NetworkTrafficCounters) -> NetworkTrafficCounters {
        let rx = rxBytes >= previous.rxBytes ? (rxBytes - previous.rxBytes) : 0
        let tx = txBytes >= previous.txBytes ? (txBytes - previous.txBytes) : 0
        return NetworkTrafficCounters(rxBytes: rx, txBytes: tx)
    }

    public func adding(_ other: NetworkTrafficCounters) -> NetworkTrafficCounters {
        NetworkTrafficCounters(
            rxBytes: rxBytes &+ other.rxBytes,
            txBytes: txBytes &+ other.txBytes
        )
    }
}

public struct NetworkTrafficTotals: Codable, Equatable, Sendable {
    public let wifi: NetworkTrafficCounters
    public let cellular: NetworkTrafficCounters
    public let other: NetworkTrafficCounters

    public static let zero = NetworkTrafficTotals(wifi: .zero, cellular: .zero, other: .zero)

    public init(
        wifi: NetworkTrafficCounters = .zero,
        cellular: NetworkTrafficCounters = .zero,
        other: NetworkTrafficCounters = .zero
    ) {
        self.wifi = wifi
        self.cellular = cellular
        self.other = other
    }

    public var total: NetworkTrafficCounters {
        wifi.adding(cellular).adding(other)
    }

    public func adding(
        wifi dWifi: NetworkTrafficCounters,
        cellular dCellular: NetworkTrafficCounters,
        other dOther: NetworkTrafficCounters
    ) -> NetworkTrafficTotals {
        NetworkTrafficTotals(
            wifi: wifi.adding(dWifi),
            cellular: cellular.adding(dCellular),
            other: other.adding(dOther)
        )
    }
}

public struct DeviceTrafficRecord: Codable, Equatable, Sendable {
    public var dayKey: String
    public var monthKey: String
    public var daily: NetworkTrafficTotals
    public var monthly: NetworkTrafficTotals

    public init(
        dayKey: String,
        monthKey: String,
        daily: NetworkTrafficTotals = .zero,
        monthly: NetworkTrafficTotals = .zero
    ) {
        self.dayKey = dayKey
        self.monthKey = monthKey
        self.daily = daily
        self.monthly = monthly
    }

    public init(at date: Date = Date(), calendar: Calendar = .current) {
        self.dayKey = Self.dayKey(for: date, calendar: calendar)
        self.monthKey = Self.monthKey(for: date, calendar: calendar)
        self.daily = .zero
        self.monthly = .zero
    }

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func monthKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// Resets `monthly` when crossing into a new calendar month (1st of the month)
    /// and resets `daily` when crossing into a new calendar day.
    @discardableResult
    public mutating func rolloverIfNeeded(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let currentMonth = Self.monthKey(for: date, calendar: calendar)
        let currentDay = Self.dayKey(for: date, calendar: calendar)
        var changed = false
        if monthKey != currentMonth {
            monthKey = currentMonth
            monthly = .zero
            changed = true
        }
        if dayKey != currentDay {
            dayKey = currentDay
            daily = .zero
            changed = true
        }
        return changed
    }

    public mutating func recordDelta(
        wifi: NetworkTrafficCounters,
        cellular: NetworkTrafficCounters,
        other: NetworkTrafficCounters,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        rolloverIfNeeded(at: date, calendar: calendar)
        daily = daily.adding(wifi: wifi, cellular: cellular, other: other)
        monthly = monthly.adding(wifi: wifi, cellular: cellular, other: other)
    }
}

public enum NetworkTrafficBucket: Equatable, Sendable {
    case wifi
    case cellular
    case other
}

public struct NetworkTrafficSample: Equatable, Sendable {
    public let wifi: NetworkTrafficCounters
    public let cellular: NetworkTrafficCounters
    public let other: NetworkTrafficCounters
    public let timestamp: Date

    public init(
        wifi: NetworkTrafficCounters = .zero,
        cellular: NetworkTrafficCounters = .zero,
        other: NetworkTrafficCounters = .zero,
        timestamp: Date = Date()
    ) {
        self.wifi = wifi
        self.cellular = cellular
        self.other = other
        self.timestamp = timestamp
    }

    public var total: NetworkTrafficCounters {
        wifi.adding(cellular).adding(other)
    }
}

public struct NetworkTrafficMetrics: Equatable, Sendable {
    public let downloadBytesPerSec: Double?
    public let uploadBytesPerSec: Double?
    public let daily: NetworkTrafficTotals
    public let monthly: NetworkTrafficTotals
    public let dayKey: String
    public let monthKey: String

    public init(
        downloadBytesPerSec: Double? = nil,
        uploadBytesPerSec: Double? = nil,
        daily: NetworkTrafficTotals = .zero,
        monthly: NetworkTrafficTotals = .zero,
        dayKey: String = DeviceTrafficRecord.dayKey(for: Date()),
        monthKey: String = DeviceTrafficRecord.monthKey(for: Date())
    ) {
        self.downloadBytesPerSec = downloadBytesPerSec
        self.uploadBytesPerSec = uploadBytesPerSec
        self.daily = daily
        self.monthly = monthly
        self.dayKey = dayKey
        self.monthKey = monthKey
    }

    public static func formatSpeed(_ bytesPerSec: Double) -> String {
        let safe = max(0, bytesPerSec)
        if safe < 1024 {
            return "\(Int(safe.rounded())) B/s"
        }
        let kb = safe / 1024.0
        if kb < 1024 {
            return kb >= 100 ? String(format: "%.0f KB/s", kb) : String(format: "%.1f KB/s", kb)
        }
        let mb = kb / 1024.0
        if mb < 1024 {
            return mb >= 100 ? String(format: "%.0f MB/s", mb) : String(format: "%.1f MB/s", mb)
        }
        let gb = mb / 1024.0
        return String(format: "%.2f GB/s", gb)
    }

    public static func formatBytes(_ bytes: UInt64) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 {
            return kb >= 100 ? String(format: "%.0f KB", kb) : String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        if mb < 1024 {
            return mb >= 100 ? String(format: "%.0f MB", mb) : String(format: "%.1f MB", mb)
        }
        let gb = mb / 1024.0
        return String(format: "%.2f GB", gb)
    }
}

public struct DevicePollSnapshot: Equatable, Sendable {
    public let isScreenOn: Bool
    public let isSystemAwake: Bool
    public let batteryLevel: Int?
    public let metrics: DeviceMetrics
    public let cpuSample: CpuSample?
    public let networkSample: NetworkTrafficSample?

    public init(
        isScreenOn: Bool,
        isSystemAwake: Bool,
        batteryLevel: Int?,
        metrics: DeviceMetrics,
        cpuSample: CpuSample?,
        networkSample: NetworkTrafficSample? = nil
    ) {
        self.isScreenOn = isScreenOn
        self.isSystemAwake = isSystemAwake
        self.batteryLevel = batteryLevel
        self.metrics = metrics
        self.cpuSample = cpuSample
        self.networkSample = networkSample
    }
}
