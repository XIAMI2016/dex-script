import DexBarCore
import SwiftUI

struct SettingsView: View {
    @Bindable var store: DexStore
    @State private var searchQuery: String = ""

    private let baseFpsOptions = [30, 45, 60]
    private let baseUsbBitrateOptions = [4, 6, 8, 12, 16]
    private let baseWifiBitrateOptions = [3, 5, 8]
    private let baseDpiOptions = [420, 480, 560]
    private let baseRefreshIntervalOptions = [0, 2, 5, 10, 20, 30]
    private let baseUsbProxyPortOptions = [1080, 7899, 10808, 10809]

    private func mergedOptions(_ base: [Int], current: Int) -> [Int] {
        if base.contains(current) { return base }
        return (base + [current]).sorted()
    }

    private func matches(_ keywords: String...) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return keywords.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    private var hasHomeLayoutMatches: Bool {
        matches("性能监控条", "CPU", "内存", "温度", "主页布局") ||
        matches("显示 CPU", "性能监控条", "CPU") ||
        matches("显示内存", "性能监控条", "RAM") ||
        matches("显示温度", "性能监控条", "温度") ||
        matches("网络流量条", "流量", "网速", "网络", "traffic", "network", "主页布局") ||
        matches("显示「息屏」开关", "息屏", "休眠") ||
        matches("显示「关屏」开关", "关屏", "亮屏") ||
        matches("显示「横屏」开关", "横屏", "旋转", "强制横屏") ||
        matches("应用区", "常用 App", "宫格")
    }

    private var hasMonitoringMatches: Bool {
        matches("性能刷新频率", "刷新", "秒", "手动") ||
        matches("图标与应用包装缓存", "清理缓存", "缓存") ||
        matches("恢复默认设置", "重置", "默认")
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

    private var hasWindowPowerMatches: Bool {
        matches("跨端剪贴板同步", "剪贴板", "双向", "复制", "粘贴", "clipboard") ||
        matches("有线连接时自动共享手机网络", "网络共享", "热点", "代理", "USB", "VPN", "proxy", "tethering") ||
        matches("共享手机 VPN 网络", "VPN", "绕过", "直连", "网络共享") ||
        matches("自动配置 macOS 系统代理", "系统代理", "代理", "networksetup", "网络共享") ||
        matches("本地代理端口", "端口", "代理", "10808", "网络共享") ||
        matches("单实例运行", "单实例", "置顶") ||
        matches("程序坞显示真实应用图标", "程序坞", "Dock", "图标") ||
        matches("投屏窗口自动切换英文输入法", "输入法", "ABC", "英文") ||
        matches("关闭窗口时销毁应用", "销毁", "后台") ||
        matches("启动时重新加载应用", "重启", "重新加载") ||
        matches("投屏时保持手机常亮", "常亮", "stay-awake")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("搜索", text: $searchQuery)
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
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(width: 170)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                        )
                )
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 10)

            if !hasHomeLayoutMatches && !hasMonitoringMatches && !hasQualityMatches && !hasWindowPowerMatches {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text("未找到匹配的设置项")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 260)
            } else {
                HStack(alignment: .top, spacing: 14) {
                    if hasHomeLayoutMatches || hasMonitoringMatches {
                        VStack(spacing: 14) {
                            if hasHomeLayoutMatches { homeLayoutCard }
                            if hasMonitoringMatches { monitoringCard }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    if hasQualityMatches || hasWindowPowerMatches {
                        VStack(spacing: 14) {
                            if hasQualityMatches { qualityPerformanceCard }
                            if hasWindowPowerMatches { windowPowerCard }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
        }
        .frame(width: 680)
        .background(.ultraThinMaterial)
        .onAppear {
            store.refreshCacheStats()
        }
    }

    // MARK: - Card 1: 主页布局

    private var homeLayoutCard: some View {
        SettingsCard(title: "主页布局") {
            VStack(spacing: 8) {
                if matches("性能监控条", "CPU", "内存", "温度", "主页布局") {
                    SettingsToggleRow(
                        title: "性能监控条",
                        isOn: Binding(
                            get: { store.settings.homeLayout.showPerformanceStrip },
                            set: { v in store.updateSettings { $0.homeLayout.showPerformanceStrip = v } }
                        )
                    )
                }

                Group {
                    if matches("显示 CPU", "性能监控条", "CPU") {
                        SettingsToggleRow(
                            title: "显示 CPU",
                            indented: true,
                            isOn: Binding(
                                get: { store.settings.homeLayout.showCpu },
                                set: { v in store.updateSettings { $0.homeLayout.showCpu = v } }
                            )
                        )
                    }
                    if matches("显示内存", "性能监控条", "RAM") {
                        SettingsToggleRow(
                            title: "显示内存",
                            indented: true,
                            isOn: Binding(
                                get: { store.settings.homeLayout.showMemory },
                                set: { v in store.updateSettings { $0.homeLayout.showMemory = v } }
                            )
                        )
                    }
                    if matches("显示温度", "性能监控条", "温度") {
                        SettingsToggleRow(
                            title: "显示温度",
                            indented: true,
                            isOn: Binding(
                                get: { store.settings.homeLayout.showTemperature },
                                set: { v in store.updateSettings { $0.homeLayout.showTemperature = v } }
                            )
                        )
                    }
                }
                .disabled(!store.settings.homeLayout.showPerformanceStrip)
                .opacity(store.settings.homeLayout.showPerformanceStrip ? 1.0 : 0.45)

                if matches("网络流量条", "流量", "网速", "网络", "traffic", "network", "主页布局") {
                    SettingsToggleRow(
                        title: "网络流量条",
                        isOn: Binding(
                            get: { store.settings.homeLayout.showNetworkTraffic },
                            set: { v in store.updateSettings { $0.homeLayout.showNetworkTraffic = v } }
                        )
                    )
                }

                if matches("显示「息屏」开关", "息屏", "休眠") ||
                   matches("显示「关屏」开关", "关屏", "亮屏") ||
                   matches("显示「横屏」开关", "横屏", "旋转", "强制横屏") {
                    SettingsSubheader("底部快捷控制")
                }

                if matches("显示「息屏」开关", "息屏", "休眠") {
                    SettingsToggleRow(
                        title: "显示「息屏」开关",
                        isOn: Binding(
                            get: { store.settings.homeLayout.showSleepToggle },
                            set: { v in store.updateSettings { $0.homeLayout.showSleepToggle = v } }
                        )
                    )
                }

                if matches("显示「关屏」开关", "关屏", "亮屏") {
                    SettingsToggleRow(
                        title: "显示「关屏」开关",
                        isOn: Binding(
                            get: { store.settings.homeLayout.showScreenPowerButton },
                            set: { v in store.updateSettings { $0.homeLayout.showScreenPowerButton = v } }
                        )
                    )
                }

                if matches("显示「横屏」开关", "横屏", "旋转", "强制横屏") {
                    SettingsToggleRow(
                        title: "显示「横屏」开关",
                        isOn: Binding(
                            get: { store.settings.homeLayout.showLandscapeToggle },
                            set: { v in store.updateSettings { $0.homeLayout.showLandscapeToggle = v } }
                        )
                    )
                }

                if matches("应用区", "常用 App", "宫格") {
                    SettingsSubheader("应用区")
                    SettingsToggleRow(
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

    // MARK: - Card 2: 监测与维护

    private var monitoringCard: some View {
        SettingsCard(title: "监测与维护") {
            VStack(spacing: 10) {
                if matches("性能刷新频率", "刷新", "秒", "手动") {
                    let options = mergedOptions(baseRefreshIntervalOptions, current: store.settings.refreshIntervalSeconds)
                    HStack {
                        Text("性能刷新频率")
                            .font(.system(size: 12.5))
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
                        .frame(width: 86)
                    }
                }

                if matches("图标与应用包装缓存", "清理缓存", "缓存") {
                    HStack(alignment: .center) {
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
                }

                if matches("恢复默认设置", "重置", "默认") {
                    Button {
                        store.resetSettings()
                    } label: {
                        Text("恢复默认设置")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.regular)
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - Card 3: 画质与性能

    private var qualityPerformanceCard: some View {
        SettingsCard(title: "画质与性能") {
            VStack(spacing: 10) {
                if matches("性能预设", "省电", "均衡", "流畅", "自定义") {
                    HStack(spacing: 8) {
                        Text("性能预设")
                            .font(.system(size: 12.5))
                        Spacer(minLength: 4)
                        Picker("", selection: Binding(
                            get: { store.settings.performancePreset },
                            set: { preset in
                                store.updateSettings { $0.applyPreset(preset) }
                            }
                        )) {
                            ForEach(PerformancePreset.allCases, id: \.self) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 196)
                    }
                }

                if matches("最大帧率", "FPS", "帧率") {
                    let options = mergedOptions(baseFpsOptions, current: store.settings.maxFps)
                    HStack {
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
                                Text("\(fps)").tag(fps)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 72)
                    }
                }

                if matches("视频码率", "码率", "USB", "Wi-Fi") {
                    let usbOpts = mergedOptions(baseUsbBitrateOptions, current: store.settings.usbBitrateMbps)
                    let wifiOpts = mergedOptions(baseWifiBitrateOptions, current: store.settings.wifiBitrateMbps)
                    HStack(spacing: 6) {
                        Text("视频码率")
                            .font(.system(size: 12.5))
                        Spacer(minLength: 4)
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
                        .frame(width: 94)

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
                        .frame(width: 96)
                    }
                }

                if matches("单应用竖屏 DPI", "DPI", "竖屏") {
                    let currentDpi = store.settings.dpi ?? 560
                    let options = mergedOptions(baseDpiOptions, current: currentDpi)
                    HStack {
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
                        .frame(width: 78)
                    }
                }

                if matches("单应用横屏分辨率", "横屏", "分辨率") {
                    HStack {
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
                        .frame(width: 114)
                    }
                }

                if matches("完整 DeX 分辨率", "DeX", "分辨率") {
                    HStack {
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
                        .frame(width: 114)
                    }
                }

                if matches("静音投屏", "静音", "音频") {
                    SettingsToggleRow(
                        title: "静音投屏",
                        isOn: Binding(
                            get: { store.settings.muteAudio },
                            set: { v in store.updateSettings { $0.muteAudio = v } }
                        )
                    )
                }
            }
        }
    }

    // MARK: - Card 4: 窗口与电源行为

    private var windowPowerCard: some View {
        SettingsCard(title: "窗口与电源行为") {
            VStack(spacing: 8) {
                if matches("跨端剪贴板同步", "剪贴板", "双向", "复制", "粘贴", "clipboard") {
                    HStack {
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
                        .frame(width: 126)
                    }
                }

                if matches("有线连接时自动共享手机网络", "网络共享", "热点", "代理", "USB", "VPN", "proxy", "tethering") {
                    SettingsToggleRow(
                        title: "有线连接时自动共享手机网络",
                        isOn: Binding(
                            get: { store.settings.autoUsbTethering },
                            set: { v in store.updateSettings { $0.autoUsbTethering = v } }
                        )
                    )
                }

                if matches("共享手机 VPN 网络", "VPN", "绕过", "直连", "网络共享") {
                    SettingsToggleRow(
                        title: "共享手机 VPN 网络",
                        indented: true,
                        isOn: Binding(
                            get: { store.settings.usbTetheringUsePhoneVpn },
                            set: { v in store.updateSettings { $0.usbTetheringUsePhoneVpn = v } }
                        )
                    )
                    .help("开启时走手机默认路由（含手机 VPN）；关闭则绕过手机 VPN 直连 5G / Wi-Fi")
                }

                if matches("自动配置 macOS 系统代理", "系统代理", "代理", "networksetup", "网络共享") {
                    SettingsToggleRow(
                        title: "自动配置 macOS 系统代理",
                        indented: true,
                        isOn: Binding(
                            get: { store.settings.autoConfigureSystemProxy },
                            set: { v in store.updateSettings { $0.autoConfigureSystemProxy = v } }
                        )
                    )
                    .help("开启共享时自动配置 HTTP/HTTPS/SOCKS5 系统代理，关闭或拔线后自动还原原代理")
                }

                if matches("本地代理端口", "端口", "代理", "10808", "网络共享") {
                    HStack {
                        Text("本地代理端口")
                            .font(.system(size: 12.5))
                            .padding(.leading, 18)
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
                        .frame(width: 90)
                    }
                }

                if matches("单实例运行", "单实例", "置顶") {
                    SettingsToggleRow(
                        title: "单实例运行",
                        isOn: Binding(
                            get: { store.settings.singleInstance },
                            set: { v in store.updateSettings { $0.singleInstance = v } }
                        )
                    )
                }

                if matches("程序坞显示真实应用图标", "程序坞", "Dock", "图标") {
                    SettingsToggleRow(
                        title: "程序坞显示真实应用图标",
                        isOn: Binding(
                            get: { store.settings.dockAppIcon },
                            set: { v in store.updateSettings { $0.dockAppIcon = v } }
                        )
                    )
                }

                if matches("投屏窗口自动切换英文输入法", "输入法", "ABC", "英文") {
                    SettingsToggleRow(
                        title: "投屏窗口自动切换英文输入法",
                        isOn: Binding(
                            get: { store.settings.autoSwitchAsciiInput },
                            set: { v in store.updateSettings { $0.autoSwitchAsciiInput = v } }
                        )
                    )
                }

                if matches("关闭窗口时应用行为", "关闭窗口时销毁应用", "销毁", "后台", "移回手机", "强行停止") {
                    HStack {
                        Text("关闭窗口时应用行为")
                            .font(.system(size: 12.5))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.settings.appCloseBehavior },
                            set: { behavior in store.updateSettings { $0.appCloseBehavior = behavior } }
                        )) {
                            ForEach(AppCloseBehavior.allCases, id: \.self) { behavior in
                                Text(behavior.displayName).tag(behavior)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 126)
                    }
                    .help(store.settings.appCloseBehavior.subtitle)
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

                if matches("投屏时保持手机常亮", "常亮", "stay-awake") {
                    SettingsToggleRow(
                        title: "投屏时保持手机常亮",
                        isOn: Binding(
                            get: { store.settings.stayAwake },
                            set: { v in store.updateSettings { $0.stayAwake = v } }
                        )
                    )
                }
            }
        }
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)

            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
                )
        )
    }
}

private struct SettingsSubheader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
    }
}

private struct SettingsToggleRow: View {
    let title: String
    var indented: Bool = false
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .padding(.leading, indented ? 18 : 0)
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}
