import Foundation

public final class ConfigBridge {
    public let configDir: URL
    public var configFile: URL { configDir.appendingPathComponent("config") }
    public var guiFile: URL { configDir.appendingPathComponent("gui.json") }
    public var customShortcutsFile: URL { configDir.appendingPathComponent("file-shortcuts.json") }
    public var trafficStatsFile: URL { configDir.appendingPathComponent("traffic-stats.json") }
    public var syncPairsFile: URL { configDir.appendingPathComponent("sync-pairs.json") }
    public var syncStateFile: URL { configDir.appendingPathComponent("sync-state.json") }
    public var syncRollbackFile: URL { configDir.appendingPathComponent("sync-rollback.json") }

    public static let builtInChineseNames: [String: String] = [
        "com.tencent.mm": "微信",
        "com.tencent.mobileqq": "QQ",
        "com.tencent.wework": "企业微信",
        "tv.danmaku.bili": "哔哩哔哩",
        "com.autonavi.minimap": "高德地图",
        "com.baidu.BaiduMap": "百度地图",
        "com.xingin.xhs": "小红书",
        "com.ss.android.ugc.aweme": "抖音",
        "com.eg.android.AlipayGphone": "支付宝",
        "com.taobao.taobao": "淘宝",
        "com.jingdong.app.mall": "京东",
        "com.xunmeng.pinduoduo": "拼多多",
        "com.sankuai.meituan": "美团",
        "com.netease.cloudmusic": "网易云音乐",
        "com.tencent.qqmusic": "QQ 音乐",
        "com.sina.weibo": "微博",
        "com.zhihu.android": "知乎",
        "com.cn21.ecloud": "天翼云盘",
        "com.baidu.netdisk": "百度网盘",
        "com.alibaba.android.rimet": "钉钉",
        "com.ss.android.lark": "飞书",
        "cmb.pb": "招商银行",
        "cn.gov.tax.its": "个人所得税",
        "com.MobileTicket": "铁路 12306",
        "com.hpbr.bosszhipin": "BOSS 直聘",
        "com.quark.browser": "夸克",
        "com.tmri.app.main": "交管 12123",
        "com.chinatelecom.bestpayclient": "翼支付",
        "com.hongen.app.word": "洪恩识字",
        "com.vanke.activity": "住这儿",
        "com.twitter.android": "X",
        "com.android.chrome": "Chrome",
        "com.google.android.youtube": "YouTube",
        "com.google.android.apps.youtube.music": "YouTube Music",
        "com.google.android.apps.labs.language.tailwind": "NotebookLM",
        "com.google.android.apps.translate": "Google 翻译",
        "com.google.android.apps.docs": "Google Drive",
        "com.google.android.gm": "Gmail",
        "com.google.android.apps.bard": "Gemini",
        "com.google.android.apps.authenticator2": "Authenticator",
        "com.google.android.apps.playconsole": "Play Console",
        "com.google.earth": "Google Earth",
        "org.telegram.messenger": "Telegram",
        "com.discord": "Discord",
        "com.reddit.frontpage": "Reddit",
        "com.spotify.music": "Spotify",
        "notion.id": "Notion",
        "com.openai.chatgpt": "ChatGPT",
        "com.github.android": "GitHub",
        "com.teslamotors.tesla": "Tesla",
        "com.okinc.okex.gp": "OKX",
        "com.samsung.android.messaging": "信息",
        "com.google.android.apps.messaging": "信息"
    ]

    public init(configDir: URL) {
        self.configDir = configDir
    }

    public func readConfigValues() -> [String: String] {
        guard let content = try? String(contentsOf: configFile, encoding: .utf8) else {
            return [:]
        }
        return Self.parseKeyValueConfig(content)
    }

    public static func parseKeyValueConfig(_ content: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            var val = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
            if !key.isEmpty {
                result[key] = val
            }
        }
        return result
    }

    public func setConfigValue(key: String, value: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)

        let existing = (try? String(contentsOf: configFile, encoding: .utf8)) ?? ""
        var lines = existing.isEmpty ? [] : existing.components(separatedBy: .newlines)
        // Remove trailing empty line to avoid accumulating blank lines
        if lines.last == "" { lines.removeLast() }

        var replaced = false
        for i in lines.indices {
            if lines[i].hasPrefix("\(key)=") {
                lines[i] = "\(key)=\(value)"
                replaced = true
            }
        }
        if !replaced {
            lines.append("\(key)=\(value)")
        }

        let output = lines.joined(separator: "\n") + "\n"
        try? output.write(to: configFile, atomically: true, encoding: .utf8)
    }

    public func loadSettings() -> AppSettings {
        let cfg = readConfigValues()
        var settings = loadGuiState().settings ?? AppSettings()
        if let audioRaw = cfg["DEX_APP_AUDIO"] {
            settings.muteAudio = (audioRaw == "0")
        }
        if let dpiRaw = cfg["DEX_APP_DPI"], let dpiVal = Int(dpiRaw) {
            settings.dpi = dpiVal
        }
        if let keepRaw = cfg["DEX_APP_KEEP"] {
            settings.keepAppOnClose = (keepRaw == "1")
        }
        return settings
    }

    public func saveSettings(_ settings: AppSettings, pinnedPackages: [String], customNames: [String: String]) {
        setConfigValue(key: "DEX_APP_AUDIO", value: settings.muteAudio ? "0" : "1")
        if let dpi = settings.dpi, dpi > 0 {
            setConfigValue(key: "DEX_APP_DPI", value: "\(dpi)")
        }
        setConfigValue(key: "DEX_APP_KEEP", value: settings.keepAppOnClose ? "1" : "0")
        saveGuiState(GuiState(
            pinnedPackages: pinnedPackages,
            customNames: customNames,
            settings: settings
        ))
    }

    public func loadGuiState() -> GuiState {
        guard let data = try? Data(contentsOf: guiFile),
              let state = try? JSONDecoder().decode(GuiState.self, from: data) else {
            return GuiState()
        }
        return state
    }

    public func saveGuiState(_ state: GuiState) {
        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) {
            try? data.write(to: guiFile, options: .atomic)
        }
    }

    public func loadCustomFileShortcuts() -> [PhoneShortcutFolder] {
        guard let data = try? Data(contentsOf: customShortcutsFile),
              let shortcuts = try? JSONDecoder().decode([PhoneShortcutFolder].self, from: data) else {
            return []
        }
        return shortcuts
    }

    public func saveCustomFileShortcuts(_ shortcuts: [PhoneShortcutFolder]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(shortcuts) {
            try? data.write(to: customShortcutsFile, options: .atomic)
        }
    }

    public func loadTrafficRecords() -> [String: DeviceTrafficRecord] {
        guard let data = try? Data(contentsOf: trafficStatsFile),
              let records = try? JSONDecoder().decode([String: DeviceTrafficRecord].self, from: data) else {
            return [:]
        }
        return records
    }

    public func saveTrafficRecords(_ records: [String: DeviceTrafficRecord]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(records) {
            try? data.write(to: trafficStatsFile, options: .atomic)
        }
    }

    public func loadFolderSyncPairs() -> [FolderSyncPair] {
        guard let data = try? Data(contentsOf: syncPairsFile),
              let pairs = try? JSONDecoder().decode([FolderSyncPair].self, from: data) else {
            return []
        }
        return pairs
    }

    public func saveFolderSyncPairs(_ pairs: [FolderSyncPair]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(pairs) {
            try? data.write(to: syncPairsFile, options: .atomic)
        }
    }

    public func loadFolderSyncBaselines() -> [UUID: FolderSyncBaseline] {
        guard let data = try? Data(contentsOf: syncStateFile),
              let raw = try? JSONDecoder().decode([String: FolderSyncBaseline].self, from: data) else {
            return [:]
        }
        var result: [UUID: FolderSyncBaseline] = [:]
        for (key, value) in raw {
            if let id = UUID(uuidString: key) {
                result[id] = value
            }
        }
        return result
    }

    public func saveFolderSyncBaselines(_ baselines: [UUID: FolderSyncBaseline]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let encodedDict = Dictionary(uniqueKeysWithValues: baselines.map { ($0.key.uuidString, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(encodedDict) {
            try? data.write(to: syncStateFile, options: .atomic)
        }
    }

    public func loadFolderSyncRollbacks() -> [UUID: FolderSyncRollbackRecord] {
        guard let data = try? Data(contentsOf: syncRollbackFile),
              let raw = try? JSONDecoder().decode([String: FolderSyncRollbackRecord].self, from: data) else {
            return [:]
        }
        var result: [UUID: FolderSyncRollbackRecord] = [:]
        for (key, value) in raw {
            if let id = UUID(uuidString: key) {
                result[id] = value
            }
        }
        return result
    }

    public func saveFolderSyncRollbacks(_ rollbacks: [UUID: FolderSyncRollbackRecord]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let encodedDict = Dictionary(uniqueKeysWithValues: rollbacks.map { ($0.key.uuidString, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(encodedDict) {
            try? data.write(to: syncRollbackFile, options: .atomic)
        }
    }
}
