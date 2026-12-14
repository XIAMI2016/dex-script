import Foundation

public struct PhoneRotationState: Equatable, Sendable {
    public let accelerometerRotation: Int?
    public let userRotation: Int?

    public init(accelerometerRotation: Int?, userRotation: Int?) {
        self.accelerometerRotation = accelerometerRotation
        self.userRotation = userRotation
    }

    public var hasAnyValue: Bool {
        accelerometerRotation != nil || userRotation != nil
    }
}

public struct AdbDeviceConnection: Equatable, Sendable {
    public let serial: String
    public let transport: DeviceTransport
    public let transportID: String?

    public init(serial: String, transport: DeviceTransport, transportID: String? = nil) {
        self.serial = serial
        self.transport = transport
        self.transportID = transportID
    }
}

public final class AdbService {
    public let tools: DexToolPaths

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    /// Lightweight connection probe using only local `adb devices -l` (zero phone-side shell calls),
    /// including `transport_id` so fast USB unplug/replug events are detected reliably.
    public func detectConnectedDevice() async -> AdbDeviceConnection? {
        let devRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["devices", "-l"],
            timeout: 5
        )
        guard devRes.exitCode == 0 else { return nil }
        return Self.parsePreferredDeviceConnection(devRes.stdout)
    }

    /// Lightweight connection probe using only local `adb devices -l` (zero phone-side shell calls).
    public func detectConnectedSerial() async -> (String, DeviceTransport)? {
        guard let conn = await detectConnectedDevice() else { return nil }
        return (conn.serial, conn.transport)
    }

    public func detectDevice() async -> PhoneDevice? {
        guard let (serial, transport) = await detectConnectedSerial() else {
            return nil
        }

        let script = """
        echo "---MKT---"
        getprop ro.product.marketname 2>/dev/null
        echo "---MOD---"
        getprop ro.product.model 2>/dev/null
        echo "---OUI---"
        getprop ro.build.version.oneui 2>/dev/null
        echo "---BAT---"
        dumpsys battery 2>/dev/null | grep -E "level:"
        echo "---PWR---"
        dumpsys power 2>/dev/null | grep -m1 "mWakefulness="
        echo "---SF---"
        dumpsys SurfaceFlinger 2>/dev/null | grep -m1 "powerMode="
        """
        let raw = await shell(serial: serial, [script], timeout: 5)
        let sections = Self.parseSections(raw)

        let market = (sections["MKT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (sections["MOD"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = !market.isEmpty ? market : (!model.isEmpty ? model : serial)

        let battery = Self.parseBatteryLevel(sections["BAT"] ?? "")
        let oneUI = Self.parseOneUIVersion(sections["OUI"] ?? "")
        let powerOut = sections["PWR"] ?? ""
        let sfOut = sections["SF"] ?? ""
        let awake = Self.parseIsScreenAwake(powerOut)
        let screenOn = Self.parseIsScreenOn(surfaceFlingerOutput: sfOut, powerOutput: powerOut)

        return PhoneDevice(
            serial: serial,
            modelName: name,
            transport: transport,
            batteryLevel: battery,
            oneUIVersion: oneUI,
            isScreenOn: screenOn,
            isSystemAwake: awake
        )
    }

    public func sleepScreen(serial: String) async {
        _ = await shell(serial: serial, ["input", "keyevent", "KEYCODE_SLEEP"], timeout: 4)
    }

    public func wakeScreen(serial: String) async {
        _ = await shell(
            serial: serial,
            ["input -d 0 keyevent KEYCODE_WAKEUP 2>/dev/null || input keyevent KEYCODE_WAKEUP"],
            timeout: 4
        )
    }

    public func forceStopApp(serial: String, packageName: String) async {
        _ = await shell(serial: serial, ["am", "force-stop", packageName], timeout: 4)
    }

    /// Checks whether the phone's lockscreen / keyguard is currently locked.
    /// Queries lightweight `dumpsys trust` first and only falls back to `dumpsys window policy`
    /// when `deviceLocked=` is unavailable, avoiding heavy full `dumpsys window` calls.
    public func isDeviceLocked(serial: String) async -> Bool {
        let script = """
        T=$(dumpsys trust 2>/dev/null | grep -m1 "deviceLocked=")
        echo "---TRUST---"
        echo "$T"
        if [ -z "$T" ]; then
          echo "---WIN---"
          dumpsys window policy 2>/dev/null | grep -E -m3 "isStatusBarKeyguard=|mDreamingLockscreen="
        fi
        """
        let raw = await shell(serial: serial, [script], timeout: 4)
        let sections = Self.parseSections(raw)
        return Self.parseIsDeviceLocked(
            trustOutput: sections["TRUST"] ?? "",
            windowOutput: sections["WIN"] ?? ""
        )
    }

    /// Fetches physical screen power state, wakefulness, battery level, optional CPU/RAM/temp metrics,
    /// and optional `/proc/net/dev` network traffic counters in a single lightweight `adb shell` round-trip.
    /// Reads sysfs battery stats when available to avoid unnecessary Binder IPC (`dumpsys battery`) and never invokes heavy `top`.
    public func fetchLiveSnapshot(
        serial: String,
        previousCpuSample: CpuSample?,
        includeMetrics: Bool = true,
        includeNetworkTraffic: Bool = true
    ) async -> DevicePollSnapshot {
        var scriptLines: [String] = []
        if includeMetrics {
            scriptLines.append(contentsOf: [
                #"echo "---STAT---""#,
                "head -n 1 /proc/stat 2>/dev/null",
                #"echo "---LOAD---""#,
                "cat /proc/loadavg 2>/dev/null",
                #"echo "---NPROC---""#,
                "nproc 2>/dev/null",
                #"echo "---MEM---""#,
                "head -n 5 /proc/meminfo 2>/dev/null",
                #"echo "---BAT---""#,
                "CAP=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null)",
                "TMP=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)",
                #"if [ -n "$CAP" ]; then"#,
                #"  echo "level: $CAP""#,
                #"  [ -n "$TMP" ] && echo "temperature: $TMP""#,
                "else",
                #"  dumpsys battery 2>/dev/null | grep -E "level:|temperature:""#,
                "fi"
            ])
        } else {
            scriptLines.append(contentsOf: [
                #"echo "---BAT---""#,
                "CAP=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null)",
                #"if [ -n "$CAP" ]; then"#,
                #"  echo "level: $CAP""#,
                "else",
                #"  dumpsys battery 2>/dev/null | grep -E "level:""#,
                "fi"
            ])
        }
        if includeNetworkTraffic {
            scriptLines.append(contentsOf: [
                #"echo "---NET---""#,
                "cat /proc/net/dev 2>/dev/null"
            ])
        }
        scriptLines.append(contentsOf: [
            #"echo "---PWR---""#,
            #"dumpsys power 2>/dev/null | grep -m1 "mWakefulness=""#,
            #"echo "---SF---""#,
            #"dumpsys SurfaceFlinger 2>/dev/null | grep -m1 "powerMode=""#
        ])
        let script = scriptLines.joined(separator: "\n")
        let raw = await shell(serial: serial, [script], timeout: 4)
        let sampledAt = Date()
        let sections = Self.parseSections(raw)

        let batSection = sections["BAT"] ?? ""
        let pwrSection = sections["PWR"] ?? ""
        let sfSection = sections["SF"] ?? ""

        let batteryLevel = Self.parseBatteryLevel(batSection)
        let awake = Self.parseIsScreenAwake(pwrSection)
        let screenOn = Self.parseIsScreenOn(surfaceFlingerOutput: sfSection, powerOutput: pwrSection)

        var currentSample: CpuSample?
        var cpuPercent: Int?
        var mem: (usedMB: Int, totalMB: Int, percent: Int)?
        var tempC: Double?

        if includeMetrics {
            let statSection = sections["STAT"] ?? ""
            let loadSection = sections["LOAD"] ?? ""
            let nprocSection = sections["NPROC"] ?? ""
            let memSection = sections["MEM"] ?? ""

            currentSample = Self.parseProcStatCpu(statSection)
            if let prev = previousCpuSample, let curr = currentSample {
                cpuPercent = Self.computeCpuPercent(previous: prev, current: curr)
            } else {
                // Fallback for the first /proc/stat baseline sample or Android builds that restrict /proc/stat
                cpuPercent = Self.parseLoadAvgCpuPercent(
                    loadavgOutput: loadSection,
                    coreCountOutput: nprocSection
                )
            }
            mem = Self.parseMemInfo(memSection)
            tempC = Self.parseBatteryTemperature(batSection)
        }

        let networkSample: NetworkTrafficSample? = includeNetworkTraffic
            ? Self.parseProcNetDev(sections["NET"] ?? "", timestamp: sampledAt)
            : nil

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
            cpuSample: currentSample,
            networkSample: networkSample
        )
    }

    /// Reads `/proc/net/dev` to establish a network traffic baseline when a device connects.
    public func fetchNetworkTrafficSample(serial: String) async -> NetworkTrafficSample? {
        let raw = await shell(serial: serial, ["cat /proc/net/dev 2>/dev/null"], timeout: 3)
        return Self.parseProcNetDev(raw, timestamp: Date())
    }

    public func fetchApps(
        serial: String,
        customNames: [String: String],
        cachedAppNames: [String: String] = [:]
    ) async -> [PhoneApp] {
        async let scrcpyList = ShellRunner.run(
            executable: tools.scrcpyPath,
            arguments: ["-s", serial, "--list-apps"],
            environment: ["ADB": tools.adbPath],
            timeout: 20
        )
        async let launcherActivities = shell(
            serial: serial,
            [
                "cmd", "package", "query-activities", "--brief",
                "--user", "0",
                "-a", "android.intent.action.MAIN",
                "-c", "android.intent.category.LAUNCHER"
            ],
            timeout: 8
        )

        let listOut = await scrcpyList
        let launcherOut = await launcherActivities

        return Self.mergeAppLists(
            scrcpyListOutput: listOut.stdout + "\n" + listOut.stderr,
            launcherOutput: launcherOut,
            customNames: customNames,
            cachedAppNames: cachedAppNames
        )
    }

    public func fetchScrcpyVirtualDisplayIDs(serial: String) async -> Set<Int> {
        let out = await shell(
            serial: serial,
            ["dumpsys display | grep 'DisplayViewport{type=VIRTUAL'"],
            timeout: 4
        )
        return Self.parseScrcpyVirtualDisplayIDs(out)
    }

    public func lockVirtualDisplayLandscape(serial: String, displayID: Int) async {
        guard displayID > 0 else { return }
        let script = """
        wm set-ignore-orientation-request -d \(displayID) true; \
        wm fixed-to-user-rotation -d \(displayID) enabled; \
        wm user-rotation -d \(displayID) lock 0
        """
        _ = await shell(serial: serial, [script], timeout: 4)
    }

    public func enableAutoRotationOnVirtualDisplay(serial: String, displayID: Int) async {
        guard displayID > 0 else { return }
        let script = """
        wm set-ignore-orientation-request -d \(displayID) false; \
        wm fixed-to-user-rotation -d \(displayID) disabled; \
        wm user-rotation -d \(displayID) free
        """
        _ = await shell(serial: serial, [script], timeout: 4)
    }

    /// Reads the phone's current system auto-rotation (`accelerometer_rotation`) and locked
    /// orientation (`user_rotation`) settings in a single `adb shell` call.
    public func fetchPhoneRotationState(serial: String) async -> PhoneRotationState {
        let script = """
        echo "---ACCEL---"
        settings get system accelerometer_rotation 2>/dev/null
        echo "---USER---"
        settings get system user_rotation 2>/dev/null
        """
        let raw = await shell(serial: serial, [script], timeout: 4)
        return Self.parsePhoneRotationState(raw)
    }

    /// Enables or disables the phone's system auto-rotation (`accelerometer_rotation`).
    public func setPhoneAutoRotation(serial: String, enabled: Bool) async {
        let value = enabled ? "1" : "0"
        _ = await shell(serial: serial, ["settings", "put", "system", "accelerometer_rotation", value], timeout: 4)
    }

    /// Restores the phone's previously saved system rotation settings.
    public func restorePhoneRotationState(serial: String, state: PhoneRotationState) async {
        guard let script = Self.buildRestorePhoneRotationScript(state) else { return }
        _ = await shell(serial: serial, [script], timeout: 4)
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

    /// Parses `settings get system accelerometer_rotation` and `user_rotation` section output.
    public static func parsePhoneRotationState(_ output: String) -> PhoneRotationState {
        let sections = parseSections(output)
        let accelRaw = (sections["ACCEL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let userRaw = (sections["USER"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let accel: Int?
        if let v = Int(accelRaw), v == 0 || v == 1 {
            accel = v
        } else {
            accel = nil
        }

        let user: Int?
        if let v = Int(userRaw), (0...3).contains(v) {
            user = v
        } else {
            user = nil
        }

        return PhoneRotationState(accelerometerRotation: accel, userRotation: user)
    }

    /// Builds a shell command to restore a saved `PhoneRotationState`, or `nil` if empty.
    public static func buildRestorePhoneRotationScript(_ state: PhoneRotationState) -> String? {
        var commands: [String] = []
        if let user = state.userRotation, (0...3).contains(user) {
            commands.append("settings put system user_rotation \(user)")
        }
        if let accel = state.accelerometerRotation, accel == 0 || accel == 1 {
            commands.append("settings put system accelerometer_rotation \(accel)")
        }
        return commands.isEmpty ? nil : commands.joined(separator: "; ")
    }

    /// Extracts Android virtual display IDs owned by `scrcpy` from `dumpsys display` viewport lines.
    public static func parseScrcpyVirtualDisplayIDs(_ output: String) -> Set<Int> {
        var ids: Set<Int> = []
        let pattern = #"DisplayViewport\{type=VIRTUAL[^}]*displayId=(\d+)[^}]*uniqueId='[^']*scrcpy[^']*'"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return ids }
        let nsRange = NSRange(output.startIndex..., in: output)
        for match in regex.matches(in: output, range: nsRange) {
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: output),
                  let id = Int(output[range]),
                  id > 0 else {
                continue
            }
            ids.insert(id)
        }
        return ids
    }

    public static func parsePreferredDeviceConnection(_ output: String) -> AdbDeviceConnection? {
        var firstUSB: AdbDeviceConnection?
        var firstWiFi: AdbDeviceConnection?

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("List of") || line.hasPrefix("*") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2, parts[1] == "device" else { continue }
            let serial = String(parts[0])
            let transportID = parts.dropFirst(2)
                .first { $0.hasPrefix("transport_id:") }
                .map { String($0.dropFirst("transport_id:".count)) }
            let isTCP = serial.contains(":") || serial.contains("._adb-tls-connect._tcp")
            if isTCP {
                if firstWiFi == nil {
                    firstWiFi = AdbDeviceConnection(serial: serial, transport: .wifi, transportID: transportID)
                }
            } else {
                if firstUSB == nil {
                    firstUSB = AdbDeviceConnection(serial: serial, transport: .usb, transportID: transportID)
                }
            }
        }

        if let usb = firstUSB { return usb }
        if let wifi = firstWiFi { return wifi }
        return nil
    }

    public static func parsePreferredDevice(_ output: String) -> (String, DeviceTransport)? {
        guard let conn = parsePreferredDeviceConnection(output) else { return nil }
        return (conn.serial, conn.transport)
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

    public static func parseIsDeviceLocked(trustOutput: String, windowOutput: String) -> Bool {
        for line in trustOutput.components(separatedBy: .newlines) {
            if let range = line.range(of: "deviceLocked=") {
                let rest = line[range.upperBound...]
                    .trimmingCharacters(in: .whitespaces)
                    .lowercased()
                if rest.hasPrefix("1") || rest.hasPrefix("true") {
                    return true
                }
                if rest.hasPrefix("0") || rest.hasPrefix("false") {
                    return false
                }
            }
        }
        var sawKeyguardFalse = false
        for line in windowOutput.components(separatedBy: .newlines) {
            let lower = line.lowercased()
            if lower.contains("isstatusbarkeyguard=true") || lower.contains("mdreaminglockscreen=true") {
                return true
            }
            if lower.contains("isstatusbarkeyguard=false") {
                sawKeyguardFalse = true
            }
        }
        return sawKeyguardFalse ? false : false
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

    /// Estimates CPU load percentage from `/proc/loadavg` (1-min load / core count) when `/proc/stat` is restricted.
    public static func parseLoadAvgCpuPercent(loadavgOutput: String, coreCountOutput: String) -> Int? {
        let firstToken = loadavgOutput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .first
        guard let token = firstToken, let load1 = Double(token) else { return nil }
        let cores = Int(coreCountOutput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 8
        let safeCores = max(1, cores)
        let pct = Int((load1 / Double(safeCores) * 100.0).rounded())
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

    /// Classifies an Android network interface from `/proc/net/dev` into Wi-Fi, Cellular, or Other.
    /// Excludes loopback, VPN (`tun*`), Qualcomm IPA mux parent (`rmnet_ipa*`), 464XLAT (`v4-*`/`clat*`),
    /// and virtual/tunnel interfaces to prevent double-counting.
    public static func classifyNetworkInterface(_ rawName: String) -> NetworkTrafficBucket? {
        let name = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            .lowercased()
        guard !name.isEmpty, name != "lo" else { return nil }

        let excludedPrefixes = [
            "dummy", "ifb", "tun", "tap", "wg", "ppp", "sit", "gre",
            "ip_vti", "ip6_", "ip6tnl", "ip6gre", "tunl", "erspan",
            "epdg", "p2p", "wifi-aware", "aware", "softap", "ap",
            "v4-", "clat", "rmnet_ipa", "rmnet_ctl", "r_rmnet",
            "bond", "br", "docker", "veth", "usb"
        ]
        if excludedPrefixes.contains(where: { name.hasPrefix($0) }) {
            return nil
        }

        if name.hasPrefix("wlan") {
            return .wifi
        }
        if name.hasPrefix("rmnet_data") || name.hasPrefix("ccmni") || name.hasPrefix("wwan") ||
           name.hasPrefix("pdp") || name.hasPrefix("seth_lte") || name.hasPrefix("cell") ||
           name.hasPrefix("cdma") || name.hasPrefix("gprs") {
            return .cellular
        }
        if name.hasPrefix("rmnet") {
            let suffix = name.dropFirst("rmnet".count)
            if let first = suffix.first, first.isNumber {
                return .cellular
            }
            return nil
        }
        if name.hasPrefix("eth") {
            return .other
        }
        return nil
    }

    /// Parses `/proc/net/dev` and aggregates RX/TX byte counters by transport bucket.
    public static func parseProcNetDev(_ output: String, timestamp: Date = Date()) -> NetworkTrafficSample? {
        var wifiRx: UInt64 = 0
        var wifiTx: UInt64 = 0
        var cellRx: UInt64 = 0
        var cellTx: UInt64 = 0
        var otherRx: UInt64 = 0
        var otherTx: UInt64 = 0
        var sawValidRow = false

        for rawLine in output.components(separatedBy: .newlines) {
            guard let colonIndex = rawLine.firstIndex(of: ":") else { continue }
            let iface = String(rawLine[..<colonIndex])
            let statsPart = rawLine[rawLine.index(after: colonIndex)...]
            let fields = statsPart.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 9,
                  let rx = UInt64(fields[0]),
                  let tx = UInt64(fields[8]) else {
                continue
            }
            sawValidRow = true
            guard let bucket = classifyNetworkInterface(iface) else { continue }
            switch bucket {
            case .wifi:
                wifiRx &+= rx
                wifiTx &+= tx
            case .cellular:
                cellRx &+= rx
                cellTx &+= tx
            case .other:
                otherRx &+= rx
                otherTx &+= tx
            }
        }

        guard sawValidRow else { return nil }
        return NetworkTrafficSample(
            wifi: NetworkTrafficCounters(rxBytes: wifiRx, txBytes: wifiTx),
            cellular: NetworkTrafficCounters(rxBytes: cellRx, txBytes: cellTx),
            other: NetworkTrafficCounters(rxBytes: otherRx, txBytes: otherTx),
            timestamp: timestamp
        )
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

    public static func parseLauncherPackages(_ output: String) -> Set<String> {
        var result: Set<String> = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let slashIdx = line.firstIndex(of: "/") else { continue }
            let pkg = String(line[..<slashIdx])
            if looksLikePackage(pkg) {
                result.insert(pkg)
            }
        }
        return result
    }

    public static func mergeAppLists(
        scrcpyListOutput: String,
        pmThirdPartyOutput: String = "",
        launcherOutput: String = "",
        customNames: [String: String],
        cachedAppNames: [String: String] = [:]
    ) -> [PhoneApp] {
        var byPackage: [String: PhoneApp] = [:]
        let launcherPackages = parseLauncherPackages(launcherOutput)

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
                        englishName: name.isEmpty ? (cachedAppNames[pkg] ?? "") : name,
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
                    englishName: name.isEmpty ? (cachedAppNames[pkg] ?? "") : name,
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

        if !launcherPackages.isEmpty {
            // Keep only apps that have a real LAUNCHER activity in User 0.
            byPackage = byPackage.filter { launcherPackages.contains($0.key) }

            // Add launchable apps missed by `scrcpy --list-apps` (e.g. Samsung Deep Sleeping apps with enabled=4).
            for pkg in launcherPackages where byPackage[pkg] == nil {
                let custom = customNames[pkg] ?? ConfigBridge.builtInChineseNames[pkg]
                byPackage[pkg] = PhoneApp(
                    packageName: pkg,
                    englishName: cachedAppNames[pkg] ?? "",
                    customName: custom,
                    isSystem: false
                )
            }
        } else {
            // Legacy fallback when launcher query output is unavailable.
            for rawLine in pmThirdPartyOutput.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.hasPrefix("package:") else { continue }
                let pkg = String(line.dropFirst("package:".count))
                guard looksLikePackage(pkg) else { continue }
                if byPackage[pkg] == nil {
                    let custom = customNames[pkg] ?? ConfigBridge.builtInChineseNames[pkg]
                    byPackage[pkg] = PhoneApp(
                        packageName: pkg,
                        englishName: cachedAppNames[pkg] ?? "",
                        customName: custom,
                        isSystem: false
                    )
                }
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
