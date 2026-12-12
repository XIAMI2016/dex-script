# DexBar (macOS) 修改记录

## 2026-12-12 — 自动关屏可靠性修复、拔线自动恢复亮屏与三档关闭应用策略

### 主要改动
1. **修复自动关屏失效并完善断连/退出亮屏生命周期（`DexStore` / `ScrcpyDisplayPowerService`）**
   - 移除 `applyAutoScreenOffPolicy` 中基于过期 `isScreenOn == false` 缓存跳过关屏的逻辑，未锁屏下启动新窗口及单实例复用窗口均可靠执行物理关屏；`ensurePhysicalScreen` 增加失败重试与状态栏错误提示。
   - 控制通道 `scrcpy-server` 改为 `cleanup=true`（并在建连时重新推送 jar），投屏关屏期间直接拔线或断连时由 `scrcpy-server` 原生清理机制自动恢复物理屏供电；`sleepDeviceAfterAllSessionsClosed` 与手动休眠调整为先发 `KEYCODE_SLEEP` 再断开控制通道，避免休眠前闪亮屏；正常退出 DexBar（`Cmd+Q`）时恢复旋转设置并唤醒亮屏。
2. **三档「关闭窗口时应用行为」策略（`AppSettings` / `SettingsView` / `DexStore`）**
   - 新增 `AppCloseBehavior` 枚举并将默认策略调整为 **「仅关闭界面」**（销毁虚拟屏 UI，不再执行 `am force-stop`，避免关闭 Clash 等窗口时误杀 VPN / 后台服务，交由手机系统自行回收）；同时支持 **「移回手机」**（`--no-vd-destroy-content`）与 **「强行停止」**（`am force-stop`），并无缝兼容迁移旧配置。
3. **测试与文档**
   - 新增 `ScrcpyDisplayPowerService.buildServerArguments` 断言与 `testAppCloseBehaviorDefaultsMigrationAndFlags` 单元测试（共 34 项全部通过），完成真机（Galaxy S24+）关屏、断连恢复亮屏与休眠不闪亮验证，同步更新 `README.md` 与 `doc/ARCHITECTURE_CODEMAP.md`。

---

## 2026-12-12 — 有线 USB 网络共享（ADB 隧道代理 + 可选共享/绕过手机 VPN）

### 主要改动
1. **手机端零依赖混合协议代理（`macos/proxy/`）**
   - 使用 Go 标准库编写轻量代理（交叉编译静态 ARM64 二进制 `dexbar-proxy-arm64`），通过 Linux 抽象 Unix Socket (`@dexbar-proxy`) + `adb forward` 转发至本机端口（默认 `10808`），零驱动、无需 Root/sudo、切换时不触发 USB 重枚举、不中断正在进行的投屏 / DeX 会话。
   - 单端口自动识别 **HTTP/HTTPS (`CONNECT`)** 与 **SOCKS5** 协议；动态读取 `dumpsys connectivity` 的活跃网络与 `DnsAddresses`（优先 VPN `tun0` DNS，回退运营商/Wi-Fi DNS 与公共 DNS）。
   - 支持 `--bypass-vpn`：通过 Android `/dev/socket/fwmarkd` `SELECT_NETWORK`（自动兼容 Android 12+ 16 字节与旧版 12 字节协议）将出站 TCP/DNS Socket 绑定到物理默认网卡，手动选择是否绕过手机 VPN 直连 5G / Wi-Fi。
2. **macOS 系统代理无损快照与生命周期管理（`MacSystemProxyService` / `UsbTetheringService` / `DexStore`）**
   - 开启共享前为每个活跃网络服务完整快照原有 Web / Secure Web / SOCKS 代理，关闭共享、拔线、切 Wi-Fi、Mac 休眠、退出 DexBar 或代理异常退出时自动精准还原。
   - 支持有线接入自动开启（防同一会话重复触发）、顶部热点快捷按钮一键启停，以及设置中实时切换「共享手机 VPN 网络」「自动配置 macOS 系统代理」「本地代理端口」。
3. **打包、测试与文档**
   - `macos/build-app.sh` 自动编译并打包 `dexbar-proxy-arm64` 至 `DexBar.app/Contents/Resources/`。
   - 新增 Go 代理单元测试（2 项）与 Swift 单元测试（2 项，共 33 项全部通过），并在 Galaxy S24+（One UI 8.5 / Android 16）上完成含 VPN 与绕过 VPN 双模式真机验证。

---

## 2026-12-07 — 常用 App 扩展至 10 个（5×2 两行宫格）

### 主要改动
1. **常用 App 上限提升至 10 个**
   - 在 `GuiState` 中集中定义 `maxPinnedCount = 10`，`DexStore` 复用该常量用于配置读取与钉选上限校验，首次空列表初始化保持默认填充 5 个（1 满行）。
2. **5×2 两行宫格与主弹窗高度适配**
   - `PinnedAppsView` 保持 5 列 `LazyVGrid`，支持最多 10 个常用 App 自动排成两行；标题栏右侧新增 `x/10` 计数提示，微调图标尺寸（`46 → 42pt`）与行距（`8 → 6pt`）。
   - `PopoverRootView` 主弹窗高度由 `536` 调整为 `600`（宽 `356` 不变），保障两行展示时下方「全部应用」列表的可视高度。
3. **测试与文档**
   - 新增 `testPinnedAppsMaxCountAndTenItemPersistence` 单元测试（共 30 项测试全部通过），并同步更新 `README.md` 与 `doc/ARCHITECTURE_CODEMAP.md`。

---

## 2026-11-26（二）— 独立设置窗口、低功耗降温优化、单实例与程序坞真实图标

### 主要改动
1. **新增独立双栏「设置」窗口（`SettingsView.swift`）**
   - 在主页右上角新增齿轮设置入口，打开独立 macOS 设置窗口（带顶部搜索过滤、自动隐藏空卡片与非预设值动态兼容）。
   - **主页布局**：支持独立控制「性能监控条（CPU / 内存 / 温度）」「CJK 开关」「息屏开关」「关屏开关」「常用 App 宫格」的显示与隐藏。
   - **画质与性能**：支持「省电 / 均衡 / 流畅 / 自定义」性能预设、FPS（30/45/60）、USB/Wi-Fi 视频码率、竖屏 DPI、横屏与 DeX 分辨率、静音投屏。
   - **窗口与电源行为**：支持「单实例运行」「程序坞显示真实应用图标」「关闭窗口时销毁应用」「启动时重新加载应用（默认开启）」「投屏时保持手机常亮（默认关闭）」。
   - **监测与维护**：支持性能刷新频率（手动 / 2s / 5s / 10s / 20s / 30s）、主页性能监控条手动刷新按钮、图标与包装缓存统计与一键清理、恢复默认设置。
2. **主页按设计图调整（保持上下等宽 `356 × 536`）**
   - 性能监控条移至顶部栏下方、搜索框上方（右侧附带手动刷新按钮）。
   - 底部栏统一为 `CJK`、`息屏`（系统真休眠）、`关屏`（物理灭屏）三枚原生 Switch 开关，并修复切换后的状态校验竞态问题。
3. **单实例唤起、关闭销毁与程序坞真实图标**
   - 新增 `AppWrapperBuilder.swift`，为每个启动的 Android 应用生成轻量 `.app` 包装包及 `.icns` 图标（右下角自动合成圆角手机角标），Dock 与 `Cmd+Tab` 显示真实应用图标和名称。
   - 单实例模式下重复点击已打开应用直接置顶唤起原窗口；关闭窗口后仅在无剩余实例且非强制重启替换时自动销毁虚拟屏并执行 `am force-stop` 清理手机端后台进程；恢复默认开启 `restartOnLaunch` 并在休眠唤醒后增加 300ms 缓冲，解决微信等应用黑屏或拉起失败。
4. **低功耗与发热优化**
   - 10 秒后台轮询精简为仅查询本机 `adb devices -l`（序列号未变时零手机端 `adb shell` 调用）。
   - `fetchLiveSnapshot` 移除重型 `top -b -n 1` 回退，首帧与 `/proc/stat` 受限机型改用轻量 `/proc/loadavg` 估算；性能监控条关闭时跳过 CPU/RAM/温度采集并清空缓存。
   - 默认档位调整为「均衡（45fps · USB 8M / Wi-Fi 5M）」且默认不开启 `--stay-awake`。
5. **完整 DeX 桌面启动兼容修复**
   - 恢复优先调用本机 `dex` 脚本并纳入进程追踪与单实例管理，显式注入 `DEX_ADB` / `DEX_SCRCPY` / Homebrew `PATH`，通过 `--` 透传 CJK IME 策略与画质参数以兼容旧版 `~/.local/bin/dex`，并在异常退出时于状态栏透出 `stderr` 报错。

### 验证与部署记录
- **单元测试**：`swift test` 全部通过（11/11，0 警告，0 失败）。
- **生产构建**：`swift build -c release` 构建成功，封装并 ad-hoc 签名 `macos/build/DexBar.app`。
- **安装重启**：同步替换并重启 `~/Applications/DexBar.app`（PID `71379`）。

---

## 2026-11-26 — 物理关屏/亮屏控制与底部性能监控优化

### 需求背景
1. 将原“息屏”功能从系统休眠/锁屏（`KEYCODE_SLEEP`）改为真正的**关闭和亮起物理屏幕**（等同 scrcpy 中的 `Cmd+O` / `Cmd+Shift+O`，保持手机唤醒与投屏不断开）。
2. 在底部栏新增手机 CPU 等性能监测信息，并删除右下角的刷新按钮。
3. 重新编译打包并替换 `~/Applications/DexBar.app` 后重启运行。

---

### 具体改动清单

#### 新增文件
- `macos/Sources/DexBarCore/Services/ScrcpyDisplayPowerService.swift`
  - 实现轻量级纯控制 `scrcpy-server` 会话（无视频、无音频、无窗口），通过本地 `adb forward` TCP 通道发送 `TYPE_SET_DISPLAY_POWER`（`[0x0A, 0x00]` 关屏 / `[0x0A, 0x01]` 亮屏）。
  - 复用已建立的控制连接以实现毫秒级响应，并在设备断开、切换或退出应用时自动清理子进程和端口转发。
- `macos/Sources/DexBarCore/Models/DeviceMetrics.swift`
  - 新增 `CpuSample`、`DeviceMetrics`（CPU%、内存已用/总量/百分比、电池温度 °C）和 `DevicePollSnapshot` 模型。

#### 修改文件
- `macos/Sources/DexBarCore/Services/ShellRunner.swift`
  - 在 `DexToolPaths` 中新增 `scrcpyServerPath` 自动探测（支持 `SCRCPY_SERVER_PATH`、同级目录及 Homebrew 符号链接解析）。
- `macos/Sources/DexBarCore/Models/PhoneDevice.swift`
  - `isScreenAwake` 重命名为 `isScreenOn`，`batteryLevel` 调整为可变属性以便实时更新。
- `macos/Sources/DexBarCore/Services/AdbService.swift`
  - 移除 `sleepScreen(serial:)`，保留 `wakeScreen(serial:)` 仅用于系统真实休眠时的兜底唤醒。
  - 新增 `fetchLiveSnapshot(serial:previousCpuSample:)`，单次 `adb shell` 合并采集 `/proc/stat`（含 `top` 回退）、`/proc/meminfo`、`dumpsys battery`（电量与温度）、`dumpsys power` 与 `dumpsys SurfaceFlinger`（识别 `powerMode=Off`）。
  - 新增可单测纯解析函数：`parseIsScreenOn`、`parseProcStatCpu`、`computeCpuPercent`、`parseTopCpuPercent`、`parseMemInfo`、`parseBatteryTemperature`。
- `macos/Sources/DexBar/Store/DexStore.swift`
  - 接入 `ScrcpyDisplayPowerService` 与实时 `metrics` 状态，替换原 `setScreenOff` 为 `toggleScreenPower()` / `setScreenOn(_:)`。
  - `launchApp` 仅在系统真实休眠时唤醒，不再破坏用户的物理关屏状态。
  - 新增 `shutdown()`，退出时统一停止轮询、关闭运行中窗口并断开物理屏幕控制通道。
- `macos/Sources/DexBar/Views/FooterView.swift`
  - 移除右下角 `arrow.clockwise` 刷新按钮。
  - 改为两行布局：上方为手机实时性能条（`CPU%`、`内存%` 悬停显示具体 GB、`温度 °C`，高负载/高温自动橙红提示）；下方将原「息屏」开关替换为状态清晰的「关屏 / 亮屏」药丸按钮。
- `macos/Sources/DexBar/Views/PopoverRootView.swift`
  - 弹窗高度由 `510` 微调为 `536`，保证上方应用列表可视高度不变。
- `macos/Tests/DexBarTests/DexBarTests.swift`
  - 新增 3 组单元测试，覆盖控制指令包与版本解析、SurfaceFlinger + Power 联合屏幕状态解析、CPU/RAM/温度解析。

---

### 验证与部署记录
- **单元测试**：`swift test` 全部通过（10/10，0 失败）。
- **生产构建**：`swift build -c release` 构建成功，无错误。
- **安装重启**：封装 `macos/build/DexBar.app`，替换 `~/Applications/DexBar.app`，执行本地 ad-hoc 签名并重启运行（PID `56623`）。
