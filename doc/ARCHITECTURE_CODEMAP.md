# DexBar (macOS) 代码架构与 CodeMap

> 适用目录：`macos/`  
> 技术栈：Swift 5.9+ · SwiftUI (`MenuBarExtra` + 独立 `Window`) · `@Observable` · Swift Package Manager (`macOS 14+`)

---

## 1. 整体架构分层

`macos/` 采用两层 SwiftPM Target 分离设计，便于核心逻辑独立单测：

```mermaid
flowchart TD
    subgraph App["DexBar (Executable / SwiftUI UI)"]
        AppEntry["DexBarApp.swift\nMenuBarExtra 入口 + 设置/文件传输独立窗口"]
        Popover["PopoverRootView.swift\n主弹窗布局 (356x600，顶部可配置性能监控条 + 手动刷新)"]
        Header["HeaderView.swift\n设备名 / USB-WiFi / 电量 / 文件传输 / Mirror / DeX / 设置入口"]
        Search["SearchBarView.swift\n搜索框"]
        Pinned["PinnedAppsView.swift\n常用 App 10 宫格（5×2 两行，可隐藏）"]
        List["AppListView.swift\n全部可启动应用列表（仅含 Launcher 应用）"]
        Footer["FooterView.swift\n息屏 / 关屏 / 横屏原生 Switch + 运行状态 + 退出"]
        Settings["SettingsView.swift\n独立双栏设置窗口（带搜索过滤）"]
        FileTransfer["FileTransferView.swift\n独立文件传输窗口（快捷目录 + 双向拖拽 + 实时队列）"]
        Store["DexStore.swift\n@MainActor @Observable 状态中心"]
        FStore["FileTransferStore.swift\n@MainActor @Observable 文件浏览与传输队列"]
    end

    subgraph Core["DexBarCore (Library / 无 UI 依赖)"]
        Models["Models/\nPhoneDevice · PhoneApp · AppSettings · DeviceMetrics · PhoneFileItem"]
        Adb["AdbService.swift\n轻量连接探测 / 单次合并采样 / sleep / force-stop / 虚拟屏方向控制"]
        AdbFile["AdbFileService.swift\nADB 目录列举 / push / pull / 媒体扫描 / 文件管理"]
        Power["ScrcpyDisplayPowerService.swift\n纯控制 scrcpy-server 通道 (Cmd+O / 剪贴板报文复用)"]
        Clipboard["ClipboardSyncService.swift\nMac ↔ 手机纯文本剪贴板实时同步与防回环"]
        Launcher["ScrcpyLauncher.swift + AppWrapperBuilder.swift\n单实例唤起 / 会话追踪 / 无竞态进程替换 / Dock 真实图标"]
        Config["ConfigBridge.swift\n~/.config/dex/config 与 gui.json 双向持久化"]
        Icons["ApkIconExtractor.swift + AndroidBinaryResourceParser.swift\nAPK 图标拉取、解析与本地缓存"]
        Shell["ShellRunner.swift\n异步子进程封装、PTY 流式传输与 DexToolPaths 路径探测"]
    end

    AppEntry --> Popover & Settings & FileTransfer
    Popover --> Header & Search & Pinned & List & Footer
    Header & Search & Pinned & List & Footer & Settings --> Store
    FileTransfer --> Store & FStore
    Store --> FStore
    Store --> Adb & Power & Clipboard & Launcher & Config & Icons
    Clipboard --> Power
    FStore --> AdbFile
    Adb & AdbFile & Power & Launcher & Icons --> Shell
    Adb & AdbFile & Power & Launcher & Config --> Models
```

---

## 2. 目录与文件 CodeMap

### 根目录脚本与配置
| 文件 | 职责 |
| --- | --- |
| `macos/Package.swift` | SwiftPM 包定义，声明 `DexBarCore`、`DexBar`、`DexBarTests` 三个 target |
| `macos/build-app.sh` | 编译 Release 二进制、封装 `macos/build/DexBar.app`，支持 `--install` 复制到 `~/Applications` |
| `macos/generate-icon.swift` | 生成 `Resources/AppIcon.icns` |

### `Sources/DexBar/`（UI 与状态管理）
| 文件 | 职责 |
| --- | --- |
| `DexBarApp.swift` | `@main` 入口，创建 `MenuBarExtra(.window)`、菜单栏连接状态小绿点图标以及独立 `Window("设置", id: "settings")` 与 `Window("文件传输", id: "file-transfer")` |
| `Store/DexStore.swift` | 全局唯一状态源（`@MainActor @Observable`）：10s 本地 `adb devices -l` 零手机开销连接探测、弹窗可见时按配置间隔（手动/2/5/10/20/30s）采样、息屏/物理关屏/全局强制横屏（默认自动跟随旋转）控制、单实例唤起与三档关闭策略（仅关闭界面/移回手机/强行停止）生命周期管理、缓存统计与清理，并持有并同步 `FileTransferStore` |
| `Store/FileTransferStore.swift` | 文件传输独立状态源（`@MainActor @Observable`）：目录浏览与前进/后退栈、搜索与排序、串行传输队列调度（上传/下载/取消/重试）、拖出导出临时拉取与设备断连清理 |
| `Views/PopoverRootView.swift` | 弹窗根视图（上下等宽 `356 × 600`），顶部内置可配置性能监控条（含手动刷新按钮），负责 `onAppear/onDisappear` 触发 `store.setPopoverVisible(...)` |
| `Views/HeaderView.swift` | 顶部栏：手机型号、USB/Wi-Fi 徽章、电量、文件传输 / Mirror / 完整 DeX / 重新检测按钮、打开独立设置窗口齿轮按钮 |
| `Views/FileTransferView.swift` | 独立文件传输窗口：左侧常用快捷目录与存储容量条、顶部面包屑与操作栏、Mac ↔ 手机双向拖拽、右键文件管理与底部可折叠实时传输队列 |
| `Views/SearchBarView.swift` | 应用搜索输入框，回车启动首个匹配应用 |
| `Views/PinnedAppsView.swift` | 最多 10 个常用 App 快捷网格（5×2 两行），支持右键竖屏/横屏/强制重启/停止/取消钉选（可在设置中隐藏） |
| `Views/AppListView.swift` | 展示全部具备 Launcher 入口的应用列表，悬停提供横屏启动与钉选按钮 |
| `Views/AppIconView.swift` | 应用图标渲染与首字母占位图 |
| `Views/FooterView.swift` | 底部单行控制栏：息屏（系统真休眠）、关屏（物理灭屏）、横屏（全局强制横屏，默认关闭即自动跟随旋转）三枚原生 Switch，以及运行中数量菜单与退出按钮（各项均可由设置控制显示） |
| `Views/SettingsView.swift` | 独立双栏设置窗口（带搜索过滤、自动隐藏空卡片、动态兼容非预设下拉值）：主页布局、监测与维护、画质与性能、窗口与电源行为 |

### `Sources/DexBarCore/`（核心服务与模型）
| 文件 | 职责 |
| --- | --- |
| `Models/PhoneDevice.swift` | `DeviceTransport`（USB/Wi-Fi）与 `PhoneDevice`（序列号、型号、电量、One UI 版本、`isScreenOn`、`isSystemAwake`） |
| `Models/PhoneApp.swift` | `PhoneApp` 数据模型及中英文/包名模糊匹配 |
| `Models/AppSettings.swift` | `PerformancePreset`（省电/均衡/流畅/自定义）、`LandscapeResolution`、`DexResolution`、`AppCloseBehavior`（仅关闭界面/移回手机/强行停止）、`HomeLayoutSettings`、`AppSettings` 与 `GuiState` |
| `Models/DeviceMetrics.swift` | `CpuSample`、`DeviceMetrics`（CPU/RAM/温度）、`DevicePollSnapshot` |
| `Models/PhoneFileItem.swift` | `PhoneFileItem`、`PhoneShortcutFolder`、`PhoneStorageInfo`、`TransferDirection`、`TransferStatus`、`FileTransferTask` |
| `Models/UsbTetheringState.swift` | `UsbProxyStatus`、`MacProxyEndpoint`、`MacServiceProxySnapshot`、`UsbTetheringError` |
| `Services/ShellRunner.swift` | `DexToolPaths`（探测 `adb`、`scrcpy`、`scrcpy-server`、`dex`、`dexbar-proxy-arm64` 路径及缓存目录）、带超时和防管道死锁的异步 `ShellRunner.run`，以及支持 `openpty` 与 Swift `Task` 取消的 `ShellRunner.runStreaming` |
| `Services/AdbService.swift` | 轻量本机连接探测（`detectConnectedSerial`）、单次合并设备属性探测（`detectDevice`）、单次合并性能/电源采样（`fetchLiveSnapshot`，无重型 `top` 回退，首帧与受限机型使用 `/proc/loadavg` 兜底）、`sleepScreen` / `wakeScreen` / `forceStopApp`、手机系统自动旋转快照与恢复（`fetchPhoneRotationState` / `setPhoneAutoRotation` / `restorePhoneRotationState`）、虚拟屏横屏锁定与自动旋转恢复及全部纯静态解析函数 |
| `Services/AdbFileService.swift` | ADB 文件操作封装：`ls -la` 目录解析、`df -k` 存储查询、快捷目录探测、`push`/`pull` 实时进度解析、媒体库扫描通知与 `mkdir`/`mv`/`rm`/`install` |
| `Services/ScrcpyDisplayPowerService.swift` | `actor` 封装轻量级纯控制 `scrcpy-server` 会话（开启 `cleanup=true` 确保异常断连自动恢复物理屏供电），通过 `adb forward` + TCP Socket 复用发送 `TYPE_SET_DISPLAY_POWER`（`0x0A`）与 `TYPE_SET_CLIPBOARD`（`0x09`），并以非阻塞 `DispatchSourceRead` 流式解析手机端推送的 `DeviceMessage`（`TYPE_CLIPBOARD`） |
| `Services/ClipboardSyncService.swift` | `@MainActor` 跨端纯文本剪贴板同步服务：监听 `NSPasteboard.changeCount` 变化、过滤密码管理器与 Finder 文件复制等敏感类型、维护双向防回环状态机（`ClipboardEchoGuard`）、休眠期间暂缓推送与断线自愈重连 |
| `Services/MacSystemProxyService.swift` | 封装 `networksetup` 查询、无损快照（保存各活跃网络服务原 Web/SecureWeb/SOCKS 代理）、应用与自动还原 |
| `Services/UsbTetheringService.swift` | `actor` 封装有线 USB 网络共享隧道：推送并托管手机端 `dexbar-proxy`（`macos/proxy/main.go` 交叉编译静态 ARM64，支持 HTTP/HTTPS + SOCKS5 同端口混合代理、动态 Android/VPN DNS 解析与 `fwmarkd` 绕过手机 VPN）、`adb forward` 转发、系统代理联动与异常退出自动还原 |
| `Services/ScrcpyLauncher.swift` | 构造并启动单应用虚拟屏或完整 DeX 进程：支持性能预设/自定义 FPS 与码率、单实例置顶唤起、活跃单应用会话追踪（`RunningAppSession`）、无竞态进程替换（`replaceRunning`）、`bin/dex` 兼容参数透传与 `stderr` 错误透出 |
| `Services/AppWrapperBuilder.swift` | 动态生成每个 App 对应的轻量 `.app` 包装包及 `.icns` 图标（右下角自动合成圆角手机角标，`iconBadgeVersion = 2`），使程序坞（Dock）与 `Cmd+Tab` 显示真实应用图标与名称，同时提供缓存统计与清理 |
| `Services/ConfigBridge.swift` | 读写 `~/.config/dex/config` 与 `~/.config/dex/gui.json`（完整设置持久化与 CLI 配置同步），内置常见国内 App 中文映射表 |
| `Services/ApkIconExtractor.swift` | 从手机拉取 APK 并提取高分辨率启动图标缓存至 `~/.cache/dex-menubar/icons` |
| `Services/AndroidBinaryResourceParser.swift` | 解析 Android 二进制 XML / `resources.arsc` 定位自适应图标路径 |

### `Tests/DexBarTests/`
| 文件 | 职责 |
| --- | --- |
| `DexBarTests.swift` | 覆盖设备选择、属性解析、应用列表合并、scrcpy 与 `dex` 脚本参数构建、虚拟屏 ID 解析、手机系统旋转状态解析与恢复脚本构建、APK 图标排序、配置与设置持久化（含三档关闭策略与底部「横屏」开关布局显隐）、ICNS 手机角标合成、二进制 StringPool 解析、物理屏幕控制包/服务端参数/状态解析、跨端剪贴板防回环与性能指标解析（共 34 项测试） |

---

## 3. 关键运行机制速查

1. **息屏（系统真休眠）vs 关屏（物理灭屏 `Cmd+O`）**
   - **息屏 Switch**：执行 `KEYCODE_SLEEP` / `KEYCODE_WAKEUP`，让手机进入 Android 深度休眠（Doze），适合暂停使用时彻底降温省电。
   - **关屏 Switch**：通过 `ScrcpyDisplayPowerService` 向纯控制 `scrcpy-server`（`/data/local/tmp/scrcpy-server-dexbar.jar`，开启 `cleanup=true`）发送 `[0x0A, 0x00]` / `[0x0A, 0x01]`，仅关闭物理显示面板，保持系统唤醒与投屏不断开；未锁屏启动或单实例复用单应用 / DeX 时均幂等关屏（带失败重试与状态提示），异常拔线断连时由 `scrcpy-server` 原生 `CleanUp` 自动恢复亮屏；正常退出 DexBar 时恢复旋转设置并唤醒亮屏；进入系统休眠时先发 `KEYCODE_SLEEP` 再断开控制通道防止闪亮。
   - 两者均先释放 toggling 锁再执行 `syncLiveSnapshot()` 校验，确保手动刷新模式下状态同步准确。

2. **低开销性能监测与发热控制**
   - **后台零手机壳开销**：10 秒后台轮询仅调用本机 `adb devices -l`（`detectConnectedSerial`）；设备序列号与传输方式未变时，不向手机发起任何 `adb shell`。
   - **按需采样**：仅在 Popover 可见期间按设置频率（`手动` / `2s` / `5s` / `10s` / `20s` / `30s`）执行单次合并 `adb shell`；关闭「性能监控条」时跳过 CPU/RAM/温度采集并清空旧基线；移除重型 `top -b -n 1` 回退，首帧与 `/proc/stat` 受限机型改用轻量 `/proc/loadavg`。
   - **默认省电档位**：默认采用「均衡（45fps · USB 8M / Wi-Fi 5M）」且默认关闭 `--stay-awake`。

3. **单实例唤起、退出销毁与程序坞真实图标**
   - 当 `scrcpyServerPath` 可用且开启「程序坞显示真实应用图标」时，`AppWrapperBuilder` 在 `~/.cache/dex-menubar/wrappers/<pkg>.app` 生成轻量包装包与带右下角手机角标的 `.icns` 图标，Dock 与 `Cmd+Tab` 均显示真实应用图标和名称。
   - 重复点击已运行应用直接激活置顶原窗口；关闭最后一个窗口（且非强制重启替换）时按 `AppCloseBehavior` 执行：默认 **「仅关闭界面」**（销毁虚拟屏 UI 但不执行 `am force-stop`，保留 Clash VPN 等后台服务交由 Android 系统回收），也可切换为 **「移回手机」**（`--no-vd-destroy-content`）或 **「强行停止」**（`am force-stop`）；默认开启 `restartOnLaunch`（`--start-app=+<pkg>`）保证微信等单任务应用稳定拉起。

4. **完整 DeX 桌面兼容启动**
   - 优先调用本机 `dex` 脚本并显式注入 `DEX_ADB`、`DEX_SCRCPY` 与 Homebrew `PATH`，通过 `--` 透传 `--display-ime-policy`、`--max-fps`、`--video-bit-rate`、`--no-audio`，兼容新旧版本 `dex` 脚本，并在非零退出时透出 `stderr` 报错。

5. **手机自动旋转按需接管与全局强制横屏**
   - **连接时不改手机设置**：仅连接手机时不修改手机系统的自动旋转设置；只有当 Mac 上首次启动应用/会话（单应用、完整 DeX 或 Mirror）时，`DexStore` 才会通过串行任务先读取并记住手机当前的 `accelerometer_rotation` 与 `user_rotation`（`PhoneRotationState`），再开启自动旋转（`accelerometer_rotation = 1`）。
   - **全部关闭后自动恢复**：当 Mac 上所有投屏窗口全部关闭（含手动关闭全部、Mac 休眠或退出 DexBar）时，先将手机恢复到之前记住的 `user_rotation` 与 `accelerometer_rotation`，再执行息屏等收尾流程；多窗口并发启停通过串行队列防竞态，不会覆盖最初记录的手机设置。
   - **默认关闭「横屏」开关（自动跟随模式）**：单应用以默认竖屏启动，启动后通过 `AdbService` 定位新创建的 `scrcpy` 虚拟屏 `displayId` 并执行 `wm set-ignore-orientation-request -d <id> false`、`wm fixed-to-user-rotation -d <id> disabled` 与 `wm user-rotation -d <id> free`，确保应用自身请求旋转（如视频全屏）时窗口自动跟随旋转。
   - **开启底部「横屏」开关（强制横屏模式）**：后续点击打开单应用自动以 `landscapeResolution` 启动，并对新虚拟屏执行 `wm set-ignore-orientation-request -d <id> true`、`wm fixed-to-user-rotation -d <id> enabled` 与 `wm user-rotation -d <id> lock 0`，避免锁定竖屏的应用（如 B站）被系统掰回竖屏；同时通过 `ScrcpyLauncher` 的 `replaceRunning` 立即无缝同步当前已开启的单应用窗口（不触发 `am force-stop` 与自动息屏）。
   - **设置显隐控制**：底部「横屏」开关由 `HomeLayoutSettings.showLandscapeToggle` 控制（默认开启），可在「设置 → 主页布局 → 底部快捷控制」中自由显示或隐藏。

6. **有线 USB 网络共享（ADB 隧道代理 + 可选共享/绕过手机 VPN）**
   - **纯用户态零中断架构**：不修改手机 USB Gadget 模式，避免 USB 重枚举导致投屏断开；由 `UsbTetheringService` 推送并托管 Go 编译的静态 ARM64 代理 `dexbar-proxy`（监听 `@dexbar-proxy`），经 `adb forward tcp:<port> localabstract:dexbar-proxy` 暴露给 Mac，单端口同时支持 HTTP/HTTPS 与 SOCKS5。
   - **动态 DNS 与 VPN 路由切换**：默认开启「共享手机 VPN 网络」时直接走手机默认路由并优先使用 VPN DNS（如 Clash `tun0`）；关闭后通过 `/dev/socket/fwmarkd` `SELECT_NETWORK` 绑定物理默认网卡 `netId` 绕过手机 VPN 直连 5G / Wi-Fi，修改设置时实时平滑重启生效。
   - **系统代理无损快照与还原**：`MacSystemProxyService` 在开启前完整记录活跃网络服务的 Web / Secure Web / SOCKS 代理配置，在手动关闭、拔线、切 Wi-Fi、Mac 休眠、退出 App 或代理意外退出时自动还原。
