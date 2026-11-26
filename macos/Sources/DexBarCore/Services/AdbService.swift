import Foundation

public final class AdbService {
    public let tools: DexToolPaths

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    public func detectDevice() async -> PhoneDevice? {
        let devRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["devices", "-l"],
            timeout: 5
        )
        guard devRes.exitCode == 0 else { return nil }
        guard let (serial, transport) = Self.parsePreferredDevice(devRes.stdout) else {
            return nil
        }

        async let marketNameRes = shell(serial: serial, ["getprop", "ro.product.marketname"])
        async let modelRes = shell(serial: serial, ["getprop", "ro.product.model"])
        async let batteryRes = shell(serial: serial, ["dumpsys", "battery"])
        async let oneUIRes = shell(serial: serial, ["getprop", "ro.build.version.oneui"])
        async let screenRes = shell(
            serial: serial,
            ["dumpsys power 2>/dev/null | grep -m1 mWakefulness=; echo ---SF---; dumpsys SurfaceFlinger 2>/dev/null | grep -m1 powerMode="]
        )

        let market = (await marketNameRes).trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (await modelRes).trimmingCharacters(in: .whitespacesAndNewlines)
        let name = !market.isEmpty ? market : (!model.isEmpty ? model : serial)

        let battery = Self.parseBatteryLevel(await batteryRes)
        let oneUI = Self.parseOneUIVersion(await oneUIRes)
        let screenParts = (await screenRes).components(separatedBy: "---SF---")
        let powerOut = screenParts.first ?? ""
        let sfOut = screenParts.count > 1 ? screenParts[1] : ""
        let screenOn = Self.parseIsScreenOn(surfaceFlingerOutput: sfOut, powerOutput: powerOut)

        return PhoneDevice(
            serial: serial,
            modelName: name,
            transport: transport,
            batteryLevel: battery,
            oneUIVersion: oneUI,
            isScreenOn: screenOn
        )
    }

    public func wakeScreen(serial: String) async {
        _ = await shell(serial: serial, ["input", "-d", "0", "keyevent", "KEYCODE_WAKEUP"])
        _ = await shell(serial: serial, ["input", "keyevent", "KEYCODE_WAKEUP"])
    }

    /// Fetches physical screen power state, wakefulness, battery level, and CPU/RAM/temp metrics
    /// in a single lightweight `adb shell` round-trip.
    public func fetchLiveSnapshot(
        serial: String,
        previousCpuSample: CpuSample?
    ) async -> DevicePollSnapshot {
        let script = """
        echo "---STAT---"
        head -n 1 /proc/stat 2>/dev/null
        echo "---MEM---"
        head -n 5 /proc/meminfo 2>/dev/null
        echo "---BAT---"
        dumpsys battery 2>/dev/null | grep -E "level:|temperature:"
        echo "---PWR---"
        dumpsys power 2>/dev/null | grep -m1 "mWakefulness="
        echo "---SF---"
        dumpsys SurfaceFlinger 2>/dev/null | grep -m1 "powerMode="
        """
        let raw = await shell(serial: serial, [script], timeout: 4)
        let sections = Self.parseSections(raw)

        let statSection = sections["STAT"] ?? ""
        let memSection = sections["MEM"] ?? ""
        let batSection = sections["BAT"] ?? ""
        let pwrSection = sections["PWR"] ?? ""
        let sfSection = sections["SF"] ?? ""

        let currentSample = Self.parseProcStatCpu(statSection)
        var cpuPercent: Int?
        if let prev = previousCpuSample, let curr = currentSample {
            cpuPercent = Self.computeCpuPercent(previous: prev, current: curr)
        } else if currentSample == nil {
            // Fallback for Android builds that restrict /proc/stat for shell UID
            let topOut = await shell(serial: serial, ["top -b -n 1 2>/dev/null | head -n 5"], timeout: 4)
            cpuPercent = Self.parseTopCpuPercent(topOut)
        }

        let mem = Self.parseMemInfo(memSection)
        let batteryLevel = Self.parseBatteryLevel(batSection)
        let tempC = Self.parseBatteryTemperature(batSection)
        let awake = Self.parseIsScreenAwake(pwrSection)
        let screenOn = Self.parseIsScreenOn(surfaceFlingerOutput: sfSection, powerOutput: pwrSection)

        let metrics = DeviceMetrics(
            cpuPercent: cpuPercent,
            memoryUsedMB: mem?.usedMB,
            memoryTotalMB: mem?.totalMB,
            memoryPercent: mem?.percent,
            temperatureCelsius: tempC
        )
        return DevicePollSnapshot(
            isScreenOn: screenOn,
            isSystemAwake: awake,
            batteryLevel: batteryLevel,
            metrics: metrics,
            cpuSample: currentSample
        )
    }

    public func fetchApps(serial: String, customNames: [String: String]) async -> [PhoneApp] {
        async let scrcpyList = ShellRunner.run(
            executable: tools.scrcpyPath,
            arguments: ["-s", serial, "--list-apps"],
            environment: ["ADB": tools.adbPath],
            timeout: 20
        )
        async let userPkgs = shell(serial: serial, ["pm", "list", "packages", "-3"])

        let listOut = await scrcpyList
        let pmOut = await userPkgs

        return Self.mergeAppLists(
            scrcpyListOutput: listOut.stdout + "\n" + listOut.stderr,
            pmThirdPartyOutput: pmOut,
            customNames: customNames
        )
    }

    public func shell(serial: String, _ args: [String], timeout: TimeInterval = 6) async -> String {
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell"] + args,
            timeout: timeout
        )
        return res.stdout.replacingOccurrences(of: "\r", with: "")
    }

    // MARK: - Pure Parsers (unit-testable)

    public static func parsePreferredDevice(_ output: String) -> (String, DeviceTransport)? {
        var firstUSB: String?
        var firstWiFi: String?

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("List of") || line.hasPrefix("*") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2, parts[1] == "device" else { continue }
            let serial = String(parts[0])
            let isTCP = serial.contains(":") || serial.contains("._adb-tls-connect._tcp")
            if isTCP {
                if firstWiFi == nil { firstWiFi = serial }
            } else {
                if firstUSB == nil { firstUSB = serial }
            }
        }

        if let usb = firstUSB { return (usb, .usb) }
        if let wifi = firstWiFi { return (wifi, .wifi) }
        return nil
    }

    public static func parseBatteryLevel(_ output: String) -> Int? {
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("level:") {
                let val = trimmed.dropFirst("level:".count).trimmingCharacters(in: .whitespaces)
                if let n = Int(val) { return n }
            }
        }
        return nil
    }

    public static func parseOneUIVersion(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = Int(trimmed), n > 0 else { return nil }
        return "\(n / 10000).\((n % 10000) / 100)"
    }

    public static func parseIsScreenAwake(_ output: String) -> Bool {
        for line in output.components(separatedBy: .newlines) {
            if let range = line.range(of: "mWakefulness=") {
                let rest = line[range.upperBound...]
                let state = rest.prefix { $0.isLetter }
                return state.lowercased() == "awake"
            }
        }
        return true
    }

    /// Combines `dumpsys SurfaceFlinger` physical `powerMode=` with `dumpsys power` `mWakefulness=`.
    /// When scrcpy turns off the physical screen via `Cmd+O` (`setDisplayPowerMode(OFF)`),
    /// `mWakefulness` stays `Awake` while SurfaceFlinger reports `powerMode=Off` (or `0`).
    public static func parseIsScreenOn(surfaceFlingerOutput: String, powerOutput: String) -> Bool {
        if !parseIsScreenAwake(powerOutput) {
            return false
        }
        for line in surfaceFlingerOutput.components(separatedBy: .newlines) {
            if let range = line.range(of: "powerMode=") {
                let rest = line[range.upperBound...]
                    .trimmingCharacters(in: .whitespaces)
                    .lowercased()
                if rest.hasPrefix("off") || rest.hasPrefix("0") {
                    return false
                }
                if rest.hasPrefix("normal") || rest.hasPrefix("on") || rest.hasPrefix("2") {
                    return true
                }
            }
        }
        return true
    }

    public static func parseBatteryTemperature(_ output: String) -> Double? {
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("temperature:") {
                let val = trimmed.dropFirst("temperature:".count).trimmingCharacters(in: .whitespaces)
                if let tenths = Int(val) {
                    return Double(tenths) / 10.0
                }
            }
        }
        return nil
    }

    public static func parseProcStatCpu(_ output: String) -> CpuSample? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("cpu ") else { continue }
            let nums = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .dropFirst()
                .compactMap { UInt64($0) }
            guard nums.count >= 4 else { return nil }
            let idle = nums[3] + (nums.count > 4 ? nums[4] : 0) // idle + iowait
            let total = nums.reduce(0, +)
            return CpuSample(total: total, idle: idle)
        }
        return nil
    }

    public static func computeCpuPercent(previous: CpuSample, current: CpuSample) -> Int? {
        guard current.total > previous.total, current.idle >= previous.idle else { return nil }
        let deltaTotal = current.total - previous.total
        let deltaIdle = current.idle - previous.idle
        guard deltaTotal > 0 else { return nil }
        let busy = deltaTotal > deltaIdle ? (deltaTotal - deltaIdle) : 0
        let pct = Int((Double(busy) / Double(deltaTotal) * 100.0).rounded())
        return min(max(pct, 0), 100)
    }

    /// Parses toybox/Android `top -b -n 1` summary line, e.g.:
    /// `800%cpu  45%user   0%nice  35%sys 720%idle ...`
    public static func parseTopCpuPercent(_ output: String) -> Int? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains("%cpu") && line.contains("%idle") else { continue }
            var totalCap: Double?
            var idleCap: Double?
            for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                if token.hasSuffix("%cpu"), let v = Double(token.dropLast(4)) {
                    totalCap = v
                } else if token.hasSuffix("%idle"), let v = Double(token.dropLast(5)) {
                    idleCap = v
                }
            }
            if let total = totalCap, let idle = idleCap, total > 0 {
                let used = max(0, total - idle)
                return min(max(Int((used / total * 100.0).rounded()), 0), 100)
            }
        }
        return nil
    }

    public static func parseMemInfo(_ output: String) -> (usedMB: Int, totalMB: Int, percent: Int)? {
        var totalKB: Int?
        var availableKB: Int?
        var freeKB: Int?
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("MemTotal:") {
                totalKB = extractFirstInt(from: line)
            } else if line.hasPrefix("MemAvailable:") {
                availableKB = extractFirstInt(from: line)
            } else if line.hasPrefix("MemFree:") {
                freeKB = extractFirstInt(from: line)
            }
        }
        guard let total = totalKB, total > 0, let avail = availableKB ?? freeKB else { return nil }
        let used = max(0, total - avail)
        let totalMB = total / 1024
        let usedMB = used / 1024
        let pct = min(max(Int((Double(used) / Double(total) * 100.0).rounded()), 0), 100)
        return (usedMB, totalMB, pct)
    }

    private static func extractFirstInt(from line: String) -> Int? {
        for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            if let v = Int(token) { return v }
        }
        return nil
    }

    private static func parseSections(_ raw: String) -> [String: String] {
        var sections: [String: [String]] = [:]
        var currentKey: String?
        for line in raw.components(separatedBy: .newlines) {
            if line.hasPrefix("---") && line.hasSuffix("---") && line.count > 6 {
                let key = String(line.dropFirst(3).dropLast(3))
                currentKey = key
                sections[key] = []
            } else if let key = currentKey {
                sections[key, default: []].append(line)
            }
        }
        return sections.mapValues { $0.joined(separator: "\n") }
    }

    public static func mergeAppLists(
        scrcpyListOutput: String,
        pmThirdPartyOutput: String,
        customNames: [String: String]
    ) -> [PhoneApp] {
        var byPackage: [String: PhoneApp] = [:]

        // Parse scrcpy --list-apps output:
        //  * Camera                         com.sec.android.app.camera
        //  - Chrome                         com.android.chrome
        // Handles wrapped lines where a long app name puts the package on the next line.
        let lines = scrcpyListOutput.components(separatedBy: .newlines)
        var pendingSystem: Bool?
        var pendingName: String?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("* ") || trimmed.hasPrefix("- ") {
                let isSys = trimmed.hasPrefix("* ")
                let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if let (name, pkg) = splitNameAndPackage(body) {
                    let custom = customNames[pkg] ?? ConfigBridge.builtInChineseNames[pkg]
                    byPackage[pkg] = PhoneApp(
                        packageName: pkg,
                        englishName: name,
                        customName: custom,
                        isSystem: isSys
                    )
                    pendingSystem = nil
                    pendingName = nil
                } else {
                    pendingSystem = isSys
                    pendingName = body
                }
            } else if let isSys = pendingSystem, let name = pendingName, looksLikePackage(trimmed) {
                let pkg = trimmed
                let custom = customNames[pkg] ?? ConfigBridge.builtInChineseNames[pkg]
                byPackage[pkg] = PhoneApp(
                    packageName: pkg,
                    englishName: name,
                    customName: custom,
                    isSystem: isSys
                )
                pendingSystem = nil
                pendingName = nil
            } else {
                pendingSystem = nil
                pendingName = nil
            }
        }

        // Merge third-party packages from `pm list packages -3` (catches apps missed by --list-apps, e.g. WeChat).
        for rawLine in pmThirdPartyOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("package:") else { continue }
            let pkg = String(line.dropFirst("package:".count))
            guard looksLikePackage(pkg) else { continue }
            if byPackage[pkg] == nil {
                let custom = customNames[pkg] ?? ConfigBridge.builtInChineseNames[pkg]
                byPackage[pkg] = PhoneApp(
                    packageName: pkg,
                    englishName: "",
                    customName: custom,
                    isSystem: false
                )
            }
        }

        return byPackage.values.sorted { lhs, rhs in
            lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    private static func splitNameAndPackage(_ body: String) -> (String, String)? {
        // scrcpy aligns package names on the right separated by 2+ spaces
        let tokens = body.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 2, let last = tokens.last else { return nil }
        let pkg = String(last)
        guard looksLikePackage(pkg) else { return nil }
        let name = tokens.dropLast().joined(separator: " ")
        return (name, pkg)
    }

    private static func looksLikePackage(_ s: String) -> Bool {
        guard s.contains("."), !s.contains(" "), !s.hasPrefix("."), !s.hasSuffix(".") else {
            return false
        }
        return s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" }
    }
}
