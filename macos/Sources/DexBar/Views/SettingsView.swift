import DexBarCore
import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
    case homeLayout
    case qualityPerformance
    case connectivity
    case windowPower
    case monitoring

    var id: String { rawValue }

    var title: String {
        switch self {
        case .homeLayout: return "主页布局"
        case .qualityPerformance: return "画质与性能"
        case .connectivity: return "连接与协作"
        case .windowPower: return "窗口与电源"
        case .monitoring: return "监测与维护"
        }
    }

    var subtitle: String {
        switch self {
        case .homeLayout: return "自定义菜单栏主弹窗中显示的快捷图标与监控条"
        case .qualityPerformance: return "调节投屏帧率、码率、分辨率与音频输出"
        case .connectivity: return "配置跨端剪贴板、短信通知与有线 USB 网络共享"
        case .windowPower: return "控制投屏窗口、程序坞图标、输入法与电源行为"
        case .monitoring: return "管理性能采样频率、本地缓存与默认设置"
        }
    }

    var iconName: String {
        switch self {
        case .homeLayout: return "square.grid.2x2.fill"
        case .qualityPerformance: return "sparkles.tv.fill"
        case .connectivity: return "link"
        case .windowPower: return "macwindow"
        case .monitoring: return "wrench.and.screwdriver.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .homeLayout: return Color.accentColor
        case .qualityPerformance: return Color.purple
        case .connectivity: return Color(red: 0.16, green: 0.68, blue: 0.34)
        case .windowPower: return Color.orange
        case .monitoring: return Color.gray
        }
    }
}

struct SettingsView: View {
    @Bindable var store: DexStore
    @State private var selectedSection: SettingsSection = .homeLayout
    @State private var searchQuery: String = ""

    private let baseFpsOptions = [30, 45, 60]
    private let baseUsbBitrateOptions = [4, 6, 8, 12, 16]
    private let baseWifiBitrateOptions = [3, 5, 8]
    private let baseDpiOptions = [420, 480, 560]
    private let baseRefreshIntervalOptions = [0, 2, 5, 10, 20, 30]
    private let baseUsbProxyPortOptions = [1080, 7899, 10808, 10809]

    private var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func mergedOptions(_ base: [Int], current: Int) -> [Int] {
        if base.contains(current) { return base }
        return (base + [current]).sorted()
    }

    private func matches(_ keywords: String...) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return keywords.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    private var hasTopIconsMatches: Bool {
        matches("顶部快捷图标", "右上角", "网络共享", "热点", "图标") ||
        matches("顶部快捷图标", "右上角", "文件传输", "图标") ||
        matches("顶部快捷图标", "右上角", "镜像投屏", "Mirror", "图标") ||
        matches("顶部快捷图标", "右上角", "完整 DeX", "DeX", "图标")
    }

    private var hasBottomControlsMatches: Bool {
        matches("底部快捷控制", "左下角", "息屏", "休眠") ||
        matches("底部快捷控制", "左下角", "关屏", "亮屏") ||
        matches("底部快捷控制", "左下角", "横屏", "旋转", "强制横屏") ||
        matches("底部快捷控制", "左下角", "截屏", "截图", "screenshot")
    }

    private var hasMetricsAppsMatches: Bool {
        matches("性能监控条", "CPU", "内存", "RAM", "温度", "主页布局") ||
        matches("网络流量条", "流量", "网速", "网络", "traffic", "network", "主页布局") ||
        matches("应用区", "常用 App", "宫格")
    }

    private var hasHomeLayoutMatches: Bool {
        hasTopIconsMatches || hasBottomControlsMatches || hasMetricsAppsMatches
    }

    private var hasQualityMatches: Bool {
        matches("性能预设", "省电", "均衡", "流畅", "自定义") ||
        matches("最大帧率", "FPS", "帧率") ||
        matches("视频码率", "码率", "USB", "Wi-Fi") ||
        matches("单应用竖屏 DPI", "DPI", "竖屏") ||
        matches("单应用横屏分辨率", "横屏", "分辨率") ||
        matches("完整 DeX 分辨率", "DeX", "分辨率") ||
        matches("静音投屏", "静音", "音频")
    }

    private var hasConnectivityMatches: Bool {
        matches("跨端剪贴板同步", "剪贴板", "双向", "复制", "粘贴", "clipboard") ||
        matches("手机短信 Mac 提醒", "短信", "SMS", "通知", "提醒", "信息") ||
        matches("有线连接时自动共享手机网络", "网络共享", "热点", "代理", "USB", "VPN", "proxy", "tethering") ||
        matches("共享手机 VPN 网络", "VPN", "绕过", "直连", "网络共享") ||
        matches("自动配置 macOS 系统代理", "系统代理", "代理", "networksetup", "网络共享") ||
        matches("本地代理端口", "端口", "代理", "10808", "网络共享")
    }

    private var hasWindowPowerMatches: Bool {
        matches("单实例运行", "单实例", "置顶") ||
        matches("程序坞显示真实应用图标", "程序坞", "Dock", "图标") ||
        matches("投屏窗口自动切换英文输入法", "输入法", "ABC", "英文") ||
        matches("关闭窗口时应用行为", "关闭窗口时销毁应用", "销毁", "后台", "移回手机", "强行停止") ||
        matches("启动时重新加载应用", "重启", "重新加载") ||
        matches("投屏时保持手机常亮", "常亮", "stay-awake")
    }

    private var hasMonitoringMatches: Bool {
        matches("性能刷新频率", "刷新", "秒", "手动") ||
        matches("图标与应用包装缓存", "清理缓存", "缓存") ||
        matches("恢复默认设置", "重置", "默认")
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 192)

            Divider()

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 720, height: 500)
        .background(.ultraThinMaterial)
        .onAppear {
            store.refreshCacheStats()
            store.refreshNotificationAuthStatus()
        }
    }

    // MARK: - Left Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("搜索设置…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
            )
            .padding(.horizontal, 12)
            .padding(.top, 14)

            VStack(spacing: 3) {
                ForEach(SettingsSection.allCases) { section in
                    let isSelected = !isSearching && selectedSection == section
                    Button {
                        searchQuery = ""
                        selectedSection = section
                    } label: {
                        HStack(spacing: 9) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(section.badgeColor)
                                    .frame(width: 22, height: 22)
                                Image(systemName: section.iconName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                            Text(section.title)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.88))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)

            Spacer()
        }
        .background(Color.primary.opacity(0.025))
    }

    // MARK: - Right Detail Pane

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(isSearching ? "搜索结果" : selectedSection.title)
                    .font(.system(size: 16, weight: .semibold))
                Text(isSearching ? "匹配关键词「\(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines))」的设置项" : selectedSection.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if isSearching {
                        if !hasHomeLayoutMatches && !hasQualityMatches && !hasConnectivityMatches && !hasWindowPowerMatches && !hasMonitoringMatches {
                            VStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 26))
                                    .foregroundStyle(.tertiary)
                                Text("未找到匹配的设置项")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 320)
                        } else {
                            if hasHomeLayoutMatches { homeLayoutContent }
                            if hasQualityMatches { qualityContent }
                            if hasConnectivityMatches { connectivityContent }
                            if hasWindowPowerMatches { windowPowerContent }
                            if hasMonitoringMatches { monitoringContent }
                        }
                    } else {
                        switch selectedSection {
                        case .homeLayout:
                            homeLayoutContent
                        case .qualityPerformance:
                            qualityContent
                        case .connectivity:
                            connectivityContent
                        case .windowPower:
                            windowPowerContent
                        case .monitoring:
                            monitoringContent
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))
    }

    // MARK: - Section 1: 主页布局

    @ViewBuilder
    private var homeLayoutContent: some View {
        if hasTopIconsMatches {
            SettingsGroup(title: "顶部快捷图标（右上角）") {
                VStack(spacing: 0) {
                    if matches("顶部快捷图标", "右上角", "网络共享", "热点", "图标") {
                        SettingsToggleRow(
                            icon: "personalhotspot",
                            title: "显示「网络共享」图标",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showUsbTetheringButton },
                                set: { v in store.updateSettings { $0.homeLayout.showUsbTetheringButton = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("顶部快捷图标", "右上角", "文件传输", "图标") {
                        SettingsToggleRow(
                            icon: "folder",
                            title: "显示「文件传输」图标",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showFileTransferButton },
                                set: { v in store.updateSettings { $0.homeLayout.showFileTransferButton = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("顶部快捷图标", "右上角", "镜像投屏", "Mirror", "图标") {
                        SettingsToggleRow(
                            icon: "macbook.and.iphone",
                            title: "显示「镜像投屏」图标",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showMirrorButton },
                                set: { v in store.updateSettings { $0.homeLayout.showMirrorButton = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("顶部快捷图标", "右上角", "完整 DeX", "DeX", "图标") {
                        SettingsToggleRow(
                            icon: "display",
                            title: "显示「完整 DeX」图标",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showDexButton },
                                set: { v in store.updateSettings { $0.homeLayout.showDexButton = v } }
                            )
                        )
                    }
                }
            }
        }

        if hasBottomControlsMatches {
            SettingsGroup(title: "底部快捷控制（左下角）") {
                VStack(spacing: 0) {
                    if matches("底部快捷控制", "左下角", "息屏", "休眠") {
                        SettingsToggleRow(
                            icon: "moon",
                            title: "显示「息屏」开关",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showSleepToggle },
                                set: { v in store.updateSettings { $0.homeLayout.showSleepToggle = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("底部快捷控制", "左下角", "关屏", "亮屏") {
                        SettingsToggleRow(
                            icon: "power",
                            title: "显示「关屏」开关",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showScreenPowerButton },
                                set: { v in store.updateSettings { $0.homeLayout.showScreenPowerButton = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("底部快捷控制", "左下角", "横屏", "旋转", "强制横屏") {
                        SettingsToggleRow(
                            icon: "rectangle.landscape.rotate",
                            title: "显示「横屏」开关",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showLandscapeToggle },
                                set: { v in store.updateSettings { $0.homeLayout.showLandscapeToggle = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("底部快捷控制", "左下角", "截屏", "截图", "screenshot") {
                        SettingsToggleRow(
                            icon: "camera.viewfinder",
                            title: "显示「截屏」按钮",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showScreenshotButton },
                                set: { v in store.updateSettings { $0.homeLayout.showScreenshotButton = v } }
                            )
                        )
                    }
                }
            }
        }

        if hasMetricsAppsMatches {
            SettingsGroup(title: "监控条与应用区") {
                VStack(spacing: 0) {
                    if matches("性能监控条", "CPU", "内存", "RAM", "温度", "主页布局") {
                        SettingsToggleRow(
                            icon: "gauge.medium",
                            title: "性能监控条",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showPerformanceStrip },
                                set: { v in store.updateSettings { $0.homeLayout.showPerformanceStrip = v } }
                            )
                        )

                        Group {
                            SettingsRowDivider()
                            SettingsToggleRow(
                                title: "显示 CPU",
                                indented: true,
                                isOn: Binding(
                                    get: { store.settings.homeLayout.showCpu },
                                    set: { v in store.updateSettings { $0.homeLayout.showCpu = v } }
                                )
                            )
                            SettingsRowDivider()
                            SettingsToggleRow(
                                title: "显示内存",
                                indented: true,
                                isOn: Binding(
                                    get: { store.settings.homeLayout.showMemory },
                                    set: { v in store.updateSettings { $0.homeLayout.showMemory = v } }
                                )
                            )
                            SettingsRowDivider()
                            SettingsToggleRow(
                                title: "显示温度",
                                indented: true,
                                isOn: Binding(
                                    get: { store.settings.homeLayout.showTemperature },
                                    set: { v in store.updateSettings { $0.homeLayout.showTemperature = v } }
                                )
                            )
                        }
                        .disabled(!store.settings.homeLayout.showPerformanceStrip)
                        .opacity(store.settings.homeLayout.showPerformanceStrip ? 1.0 : 0.45)

                        SettingsRowDivider()
                    }

                    if matches("网络流量条", "流量", "网速", "网络", "traffic", "network", "主页布局") {
                        SettingsToggleRow(
                            icon: "chart.bar",
                            title: "网络流量条",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showNetworkTraffic },
                                set: { v in store.updateSettings { $0.homeLayout.showNetworkTraffic = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("应用区", "常用 App", "宫格") {
                        SettingsToggleRow(
                            icon: "square.grid.3x2",
                            title: "显示常用 App 宫格",
                            isOn: Binding(
                                get: { store.settings.homeLayout.showPinnedApps },
                                set: { v in store.updateSettings { $0.homeLayout.showPinnedApps = v } }
                            )
                        )
                    }
                }
            }
        }
    }

    // MARK: - Section 2: 画质与性能

    @ViewBuilder
    private var qualityContent: some View {
        SettingsGroup(title: "画质预设与帧率") {
            VStack(spacing: 0) {
                if matches("性能预设", "省电", "均衡", "流畅", "自定义") {
                    SettingsRow {
                        Text("性能预设")
                            .font(.system(size: 12.5))
                        Spacer(minLength: 8)
                        Picker("", selection: Binding(
                            get: { store.settings.performancePreset },
                            set: { preset in store.updateSettings { $0.applyPreset(preset) } }
                        )) {
                            ForEach(PerformancePreset.allCases, id: \.self) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .frame(width: 210)
                    }
                    SettingsRowDivider()
                }

                if matches("最大帧率", "FPS", "帧率") {
                    let options = mergedOptions(baseFpsOptions, current: store.settings.maxFps)
                    SettingsRow {
                        Text("最大帧率 (FPS)")
                            .font(.system(size: 12.5))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.settings.maxFps },
                            set: { fps in
                                store.updateSettings {
                                    $0.maxFps = fps
                                    $0.performancePreset = .custom
                                }
                            }
                        )) {
                            ForEach(options, id: \.self) { fps in
                                Text("\(fps) FPS").tag(fps)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 96)
                    }
                    SettingsRowDivider()
                }

                if matches("视频码率", "码率", "USB", "Wi-Fi") {
                    let usbOpts = mergedOptions(baseUsbBitrateOptions, current: store.settings.usbBitrateMbps)
                    let wifiOpts = mergedOptions(baseWifiBitrateOptions, current: store.settings.wifiBitrateMbps)
                    SettingsRow {
                        Text("视频码率")
                            .font(.system(size: 12.5))
                        Spacer(minLength: 8)
                        HStack(spacing: 8) {
                            Picker("", selection: Binding(
                                get: { store.settings.usbBitrateMbps },
                                set: { mbps in
                                    store.updateSettings {
                                        $0.usbBitrateMbps = mbps
                                        $0.performancePreset = .custom
                                    }
                                }
                            )) {
                                ForEach(usbOpts, id: \.self) { mbps in
                                    Text("USB \(mbps)M").tag(mbps)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 98)

                            Picker("", selection: Binding(
                                get: { store.settings.wifiBitrateMbps },
                                set: { mbps in
                                    store.updateSettings {
                                        $0.wifiBitrateMbps = mbps
                                        $0.performancePreset = .custom
                                    }
                                }
                            )) {
                                ForEach(wifiOpts, id: \.self) { mbps in
                                    Text("Wi-Fi \(mbps)M").tag(mbps)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 102)
                        }
                    }
                }
            }
        }

        SettingsGroup(title: "分辨率与音频") {
            VStack(spacing: 0) {
                if matches("单应用竖屏 DPI", "DPI", "竖屏") {
                    let currentDpi = store.settings.dpi ?? 560
                    let options = mergedOptions(baseDpiOptions, current: currentDpi)
                    SettingsRow {
                        Text("单应用竖屏 DPI")
                            .font(.system(size: 12.5))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { currentDpi },
                            set: { dpi in store.updateSettings { $0.dpi = dpi } }
                        )) {
                            ForEach(options, id: \.self) { dpi in
                                Text("\(dpi)").tag(dpi)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 90)
                    }
                    SettingsRowDivider()
                }

                if matches("单应用横屏分辨率", "横屏", "分辨率") {
                    SettingsRow {
                        Text("单应用横屏分辨率")
                            .font(.system(size: 12.5))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.settings.landscapeResolution },
                            set: { res in store.updateSettings { $0.landscapeResolution = res } }
                        )) {
                            ForEach(LandscapeResolution.allCases, id: \.self) { res in
                                Text(res.displayName).tag(res)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 120)
                    }
                    SettingsRowDivider()
                }

                if matches("完整 DeX 分辨率", "DeX", "分辨率") {
                    SettingsRow {
                        Text("完整 DeX 分辨率")
                            .font(.system(size: 12.5))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.settings.dexResolution },
                            set: { res in store.updateSettings { $0.dexResolution = res } }
                        )) {
                            ForEach(DexResolution.allCases, id: \.self) { res in
                                Text(res.displayName).tag(res)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 120)
                    }
                    SettingsRowDivider()
                }

                if matches("静音投屏", "静音", "音频") {
                    SettingsToggleRow(
                        title: "静音投屏",
                        subtitle: "关闭投屏音频转发，降低 CPU 与电量消耗",
                        isOn: Binding(
                            get: { store.settings.muteAudio },
                            set: { v in store.updateSettings { $0.muteAudio = v } }
                        )
                    )
                }
            }
        }
    }

    // MARK: - Section 3: 连接与协作

    @ViewBuilder
    private var connectivityContent: some View {
        if matches("跨端剪贴板同步", "剪贴板", "双向", "复制", "粘贴", "clipboard") ||
           matches("手机短信 Mac 提醒", "短信", "SMS", "通知", "提醒", "信息") {
            SettingsGroup(title: "剪贴板与短信") {
                VStack(spacing: 0) {
                    if matches("跨端剪贴板同步", "剪贴板", "双向", "复制", "粘贴", "clipboard") {
                        SettingsRow {
                            Text("跨端剪贴板同步")
                                .font(.system(size: 12.5))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { store.settings.clipboardSyncMode },
                                set: { mode in store.updateSettings { $0.clipboardSyncMode = mode } }
                            )) {
                                ForEach(ClipboardSyncMode.allCases, id: \.self) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 132)
                        }
                        SettingsRowDivider()
                    }

                    if matches("手机短信 Mac 提醒", "短信", "SMS", "通知", "提醒", "信息") {
                        SettingsToggleRow(
                            title: "手机短信 Mac 提醒",
                            subtitle: "收到新短信时在 Mac 弹出系统通知，点击可直接打开短信应用",
                            isOn: Binding(
                                get: { store.settings.smsNotificationEnabled },
                                set: { v in store.updateSettings { $0.smsNotificationEnabled = v } }
                            )
                        )

                        if store.settings.smsNotificationEnabled {
                            SettingsRowDivider()
                            SettingsRow {
                                Text(store.notificationAuthStatus == .denied ? "系统通知权限未开启" : "通知服务已就绪")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(store.notificationAuthStatus == .denied ? .orange : .secondary)
                                Spacer()
                                HStack(spacing: 8) {
                                    if store.notificationAuthStatus == .denied {
                                        Button("开启权限") {
                                            store.openSystemNotificationSettings()
                                        }
                                        .controlSize(.small)
                                    }
                                    Button("测试提醒") {
                                        store.sendTestSmsNotification()
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        }

        if matches("有线连接时自动共享手机网络", "网络共享", "热点", "代理", "USB", "VPN", "proxy", "tethering") ||
           matches("共享手机 VPN 网络", "VPN", "绕过", "直连", "网络共享") ||
           matches("自动配置 macOS 系统代理", "系统代理", "代理", "networksetup", "网络共享") ||
           matches("本地代理端口", "端口", "代理", "10808", "网络共享") {
            SettingsGroup(title: "有线 USB 网络共享") {
                VStack(spacing: 0) {
                    if matches("有线连接时自动共享手机网络", "网络共享", "热点", "代理", "USB", "VPN", "proxy", "tethering") {
                        SettingsToggleRow(
                            title: "有线连接时自动共享手机网络",
                            isOn: Binding(
                                get: { store.settings.autoUsbTethering },
                                set: { v in store.updateSettings { $0.autoUsbTethering = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("共享手机 VPN 网络", "VPN", "绕过", "直连", "网络共享") {
                        SettingsToggleRow(
                            title: "共享手机 VPN 网络",
                            subtitle: "开启时走手机默认路由（含 VPN）；关闭则绕过 VPN 直连 5G / Wi-Fi",
                            isOn: Binding(
                                get: { store.settings.usbTetheringUsePhoneVpn },
                                set: { v in store.updateSettings { $0.usbTetheringUsePhoneVpn = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("自动配置 macOS 系统代理", "系统代理", "代理", "networksetup", "网络共享") {
                        SettingsToggleRow(
                            title: "自动配置 macOS 系统代理",
                            subtitle: "开启共享时自动设置系统代理，关闭或拔线后自动还原原配置",
                            isOn: Binding(
                                get: { store.settings.autoConfigureSystemProxy },
                                set: { v in store.updateSettings { $0.autoConfigureSystemProxy = v } }
                            )
                        )
                        SettingsRowDivider()
                    }

                    if matches("本地代理端口", "端口", "代理", "10808", "网络共享") {
                        SettingsRow {
                            Text("本地代理端口")
                                .font(.system(size: 12.5))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { store.settings.usbProxyPort },
                                set: { port in store.updateSettings { $0.usbProxyPort = port } }
                            )) {
                                ForEach(mergedOptions(baseUsbProxyPortOptions, current: store.settings.usbProxyPort), id: \.self) { port in
                                    Text("\(port)").tag(port)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 96)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Section 4: 窗口与电源

    @ViewBuilder
    private var windowPowerContent: some View {
        SettingsGroup(title: "应用窗口行为") {
            VStack(spacing: 0) {
                if matches("单实例运行", "单实例", "置顶") {
                    SettingsToggleRow(
                        title: "单实例运行",
                        subtitle: "重复点击已打开的应用时直接激活置顶原窗口",
                        isOn: Binding(
                            get: { store.settings.singleInstance },
                            set: { v in store.updateSettings { $0.singleInstance = v } }
                        )
                    )
                    SettingsRowDivider()
                }

                if matches("程序坞显示真实应用图标", "程序坞", "Dock", "图标") {
                    SettingsToggleRow(
                        title: "程序坞显示真实应用图标",
                        isOn: Binding(
                            get: { store.settings.dockAppIcon },
                            set: { v in store.updateSettings { $0.dockAppIcon = v } }
                        )
                    )
                    SettingsRowDivider()
                }

                if matches("投屏窗口自动切换英文输入法", "输入法", "ABC", "英文") {
                    SettingsToggleRow(
                        title: "投屏窗口自动切换英文输入法",
                        isOn: Binding(
                            get: { store.settings.autoSwitchAsciiInput },
                            set: { v in store.updateSettings { $0.autoSwitchAsciiInput = v } }
                        )
                    )
                    SettingsRowDivider()
                }

                if matches("关闭窗口时应用行为", "关闭窗口时销毁应用", "销毁", "后台", "移回手机", "强行停止") {
                    SettingsRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("关闭窗口时应用行为")
                                .font(.system(size: 12.5))
                            Text(store.settings.appCloseBehavior.subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 10)
                        Picker("", selection: Binding(
                            get: { store.settings.appCloseBehavior },
                            set: { behavior in store.updateSettings { $0.appCloseBehavior = behavior } }
                        )) {
                            ForEach(AppCloseBehavior.allCases, id: \.self) { behavior in
                                Text(behavior.displayName).tag(behavior)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 124)
                    }
                    SettingsRowDivider()
                }

                if matches("启动时重新加载应用", "重启", "重新加载") {
                    SettingsToggleRow(
                        title: "启动时重新加载应用",
                        isOn: Binding(
                            get: { store.settings.restartOnLaunch },
                            set: { v in store.updateSettings { $0.restartOnLaunch = v } }
                        )
                    )
                }
            }
        }

        if matches("投屏时保持手机常亮", "常亮", "stay-awake") {
            SettingsGroup(title: "电源控制") {
                SettingsToggleRow(
                    title: "投屏时保持手机常亮",
                    subtitle: "防止投屏期间手机自动锁屏进入休眠",
                    isOn: Binding(
                        get: { store.settings.stayAwake },
                        set: { v in store.updateSettings { $0.stayAwake = v } }
                    )
                )
            }
        }
    }

    // MARK: - Section 5: 监测与维护

    @ViewBuilder
    private var monitoringContent: some View {
        if matches("性能刷新频率", "刷新", "秒", "手动") {
            SettingsGroup(title: "性能采样") {
                let options = mergedOptions(baseRefreshIntervalOptions, current: store.settings.refreshIntervalSeconds)
                SettingsRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("性能刷新频率")
                            .font(.system(size: 12.5))
                        Text("仅在打开菜单栏主弹窗时采样，后台零手机开销")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: Binding(
                        get: { store.settings.refreshIntervalSeconds },
                        set: { v in store.updateSettings { $0.refreshIntervalSeconds = v } }
                    )) {
                        ForEach(options, id: \.self) { sec in
                            Text(sec == 0 ? "手动" : "\(sec) 秒").tag(sec)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 90)
                }
            }
        }

        if matches("图标与应用包装缓存", "清理缓存", "缓存") || matches("恢复默认设置", "重置", "默认") {
            SettingsGroup(title: "缓存与重置") {
                VStack(spacing: 0) {
                    if matches("图标与应用包装缓存", "清理缓存", "缓存") {
                        SettingsRow {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("图标与应用包装缓存")
                                    .font(.system(size: 12.5))
                                Text(store.cacheStats.formattedSummary)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("清理缓存") {
                                store.clearCaches()
                            }
                            .controlSize(.small)
                        }
                        SettingsRowDivider()
                    }

                    if matches("恢复默认设置", "重置", "默认") {
                        SettingsRow {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("恢复默认设置")
                                    .font(.system(size: 12.5))
                                Text("将所有偏好重置为推荐默认值（不影响双端同步配置）")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("恢复默认", role: .destructive) {
                                store.resetSettings()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Native Grouped Card Primitives

private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                        )
                        .shadow(color: Color.black.opacity(0.025), radius: 3, y: 1)
                )
        }
    }
}

private struct SettingsRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct SettingsRowDivider: View {
    var body: some View {
        Divider()
            .padding(.leading, 14)
    }
}

private struct SettingsToggleRow: View {
    var icon: String? = nil
    let title: String
    var subtitle: String? = nil
    var indented: Bool = false
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, indented ? 24 : 0)

            Spacer(minLength: 10)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, subtitle == nil ? 9 : 10)
    }
}
