import Foundation

/// Event-driven Android SMS monitor over ADB.
/// Uses a persistent `adb logcat -b events -T 1 notification_enqueue:I *:S` stream (zero idle CPU/JVM overhead)
/// and only queries `content://sms/inbox` when the default/known SMS app enqueues a notification.
public actor SmsMonitorService {
    private let tools: DexToolPaths

    private var activeSerial: String?
    private var isEnabled: Bool = false
    private var isStopped: Bool = false
    private var defaultSmsPackage: String?
    private var lastSeenSmsId: Int64?

    private var monitorTask: Task<Void, Never>?
    private var pendingQueryTask: Task<Void, Never>?
    private var onNewMessages: (@Sendable ([SmsMessage]) -> Void)?

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    public func updateState(
        serial: String?,
        enabled: Bool,
        onNewMessages: @escaping @Sendable ([SmsMessage]) -> Void
    ) {
        guard !isStopped else { return }
        self.onNewMessages = onNewMessages

        let shouldRun = enabled && serial != nil
        let targetChanged = (activeSerial != serial) || (isEnabled != enabled)

        activeSerial = serial
        isEnabled = enabled

        if !shouldRun {
            cancelTasks()
            if serial == nil {
                defaultSmsPackage = nil
                lastSeenSmsId = nil
            }
            return
        }

        guard let serial else { return }
        if targetChanged || monitorTask == nil {
            cancelTasks()
            defaultSmsPackage = nil
            lastSeenSmsId = nil
            monitorTask = Task { [weak self] in
                await self?.runMonitorLoop(for: serial)
            }
        }
    }

    public func stop() {
        isStopped = true
        isEnabled = false
        activeSerial = nil
        onNewMessages = nil
        cancelTasks()
    }

    public func currentDefaultSmsPackage() -> String? {
        defaultSmsPackage
    }

    public func resolveDefaultSmsPackage(serial: String) async -> String {
        if let cached = defaultSmsPackage, activeSerial == serial {
            return cached
        }
        let resolved = await fetchDefaultSmsPackage(serial: serial) ?? SmsNotificationParser.defaultFallbackSmsPackage
        if activeSerial == serial {
            defaultSmsPackage = resolved
        }
        return resolved
    }

    // MARK: - Monitor Loop

    private func cancelTasks() {
        monitorTask?.cancel()
        monitorTask = nil
        pendingQueryTask?.cancel()
        pendingQueryTask = nil
    }

    private func runMonitorLoop(for serial: String) async {
        // 1. Resolve default SMS package and baseline latest SMS _id once on connect.
        let resolvedPkg = await fetchDefaultSmsPackage(serial: serial)
            ?? SmsNotificationParser.defaultFallbackSmsPackage
        guard !Task.isCancelled, activeSerial == serial, isEnabled, !isStopped else { return }
        defaultSmsPackage = resolvedPkg

        let initialId = await fetchLatestSmsId(serial: serial) ?? 0
        guard !Task.isCancelled, activeSerial == serial, isEnabled, !isStopped else { return }
        lastSeenSmsId = initialId

        // 2. Stream notification_enqueue events from Android's events log buffer.
        while !Task.isCancelled && activeSerial == serial && isEnabled && !isStopped {
            let lineBuffer = LineBufferBox()
            let adbPath = tools.adbPath
            _ = await ShellRunner.runStreaming(
                executable: adbPath,
                arguments: [
                    "-s", serial,
                    "logcat", "-b", "events", "-T", "1",
                    "notification_enqueue:I", "*:S"
                ],
                usePTY: false
            ) { [weak self] chunk in
                let lines = lineBuffer.append(chunk)
                guard !lines.isEmpty else { return }
                Task { [weak self] in
                    await self?.handleLogcatLines(lines, serial: serial)
                }
            }

            guard !Task.isCancelled, activeSerial == serial, isEnabled, !isStopped else {
                break
            }
            // Brief backoff before reconnecting if adb logcat exited unexpectedly.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    private func handleLogcatLines(_ lines: [String], serial: String) {
        guard activeSerial == serial, isEnabled, !isStopped else { return }
        var matchedSms = false
        for line in lines {
            guard let pkg = SmsNotificationParser.parseNotificationEnqueuePackage(line: line) else {
                continue
            }
            if SmsNotificationParser.isSmsPackage(pkg, defaultSmsPackage: defaultSmsPackage) {
                matchedSms = true
                if defaultSmsPackage == nil {
                    defaultSmsPackage = pkg
                }
                break
            }
        }
        guard matchedSms else { return }
        scheduleNewSmsQuery(serial: serial)
    }

    private func scheduleNewSmsQuery(serial: String) {
        pendingQueryTask?.cancel()
        pendingQueryTask = Task { [weak self] in
            // Short debounce in case the messaging app posts two rapid notification updates for one SMS.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await self?.queryAndEmitNewMessages(serial: serial)
        }
    }

    private func queryAndEmitNewMessages(serial: String) async {
        guard activeSerial == serial, isEnabled, !isStopped else { return }
        let pkg = defaultSmsPackage ?? SmsNotificationParser.defaultFallbackSmsPackage

        if lastSeenSmsId == nil {
            lastSeenSmsId = await fetchLatestSmsId(serial: serial) ?? 0
        }
        guard let baseline = lastSeenSmsId else { return }

        var newMessages = await fetchInboxMessages(serial: serial, afterId: baseline, smsPackageName: pkg)
        if newMessages.isEmpty {
            // Retry once briefly in case notification_enqueue arrived slightly before the SMS DB commit.
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, activeSerial == serial, isEnabled, !isStopped else { return }
            let latestBaseline = lastSeenSmsId ?? baseline
            newMessages = await fetchInboxMessages(serial: serial, afterId: latestBaseline, smsPackageName: pkg)
        }

        guard !newMessages.isEmpty else { return }
        let currentBaseline = lastSeenSmsId ?? baseline
        let strictlyNew = newMessages.filter { $0.id > currentBaseline }
        guard !strictlyNew.isEmpty else { return }

        if let maxId = strictlyNew.map(\.id).max() {
            lastSeenSmsId = max(currentBaseline, maxId)
        }
        onNewMessages?(strictlyNew)
    }

    // MARK: - ADB Queries

    private func fetchDefaultSmsPackage(serial: String) async -> String? {
        let cmd = "cmd role get-role-holders android.app.role.SMS 2>/dev/null; echo '===DEX_SMS_SEP==='; settings get secure sms_default_application 2>/dev/null"
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeout: 8
        )
        guard res.exitCode == 0 else { return nil }
        let parts = res.stdout.components(separatedBy: "===DEX_SMS_SEP===")
        let roleOut = parts.first ?? ""
        let settingOut = parts.count > 1 ? parts[1] : ""
        return SmsNotificationParser.parseDefaultSmsPackage(roleOutput: roleOut, secureSettingOutput: settingOut)
    }

    private func fetchLatestSmsId(serial: String) async -> Int64? {
        let cmd = "content query --uri content://sms/inbox --projection _id --sort '_id DESC' 2>/dev/null | head -n 1"
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeout: 8
        )
        guard res.exitCode == 0 else { return nil }
        return SmsNotificationParser.parseLatestSmsId(res.stdout)
    }

    private func fetchInboxMessages(serial: String, afterId: Int64, smsPackageName: String) async -> [SmsMessage] {
        let cmd = "content query --uri content://sms/inbox --projection _id:address:date:body --where '_id > \(afterId)' --sort '_id ASC' 2>/dev/null"
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeout: 8
        )
        guard res.exitCode == 0 else { return [] }
        return SmsNotificationParser.parseContentQueryOutput(res.stdout, smsPackageName: smsPackageName)
    }
}

private final class LineBufferBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""

    func append(_ chunk: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(chunk)
        var lines: [String] = []
        while let newlineIdx = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<newlineIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(...newlineIdx)
            if !line.isEmpty {
                lines.append(line)
            }
        }
        return lines
    }
}
