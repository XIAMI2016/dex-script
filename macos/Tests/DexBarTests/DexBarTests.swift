import CoreGraphics
import Darwin
import DexBarCore
import Foundation
import XCTest

final class DexBarTests: XCTestCase {
    func testParsePreferredDevicePrefersUSBAndSkipsOffline() {
        let output = """
        List of devices attached
        192.168.1.5:37123      offline product:x model:SM_L3150
        192.168.1.8:41000      device product:e2q model:SM_S9260
        R5CX1234567            device usb:1-2 product:e2q model:SM_S9260
        """
        let preferred = AdbService.parsePreferredDevice(output)
        XCTAssertEqual(preferred?.0, "R5CX1234567")
        XCTAssertEqual(preferred?.1, .usb)

        let wifiOnly = """
        List of devices attached
        192.168.1.8:41000      device product:e2q model:SM_S9260
        """
        let wifi = AdbService.parsePreferredDevice(wifiOnly)
        XCTAssertEqual(wifi?.0, "192.168.1.8:41000")
        XCTAssertEqual(wifi?.1, .wifi)
    }

    func testParseDeviceProps() {
        XCTAssertEqual(AdbService.parseBatteryLevel("  status: 2\n  level: 87\n"), 87)
        XCTAssertEqual(AdbService.parseOneUIVersion("90000\n"), "9.0")
        XCTAssertTrue(AdbService.parseIsScreenAwake("  mWakefulness=Awake"))
        XCTAssertFalse(AdbService.parseIsScreenAwake("  mWakefulness=Dozing"))
        XCTAssertFalse(AdbService.parseIsScreenAwake("  mWakefulness=Asleep"))
        XCTAssertTrue(AdbService.parseIsDeviceLocked(trustOutput: "  deviceLocked=1\n", windowOutput: ""))
        XCTAssertFalse(AdbService.parseIsDeviceLocked(trustOutput: "  deviceLocked=0\n", windowOutput: ""))
        XCTAssertTrue(AdbService.parseIsDeviceLocked(trustOutput: "", windowOutput: "  isStatusBarKeyguard=true\n"))
        XCTAssertFalse(AdbService.parseIsDeviceLocked(trustOutput: "", windowOutput: "  isStatusBarKeyguard=false\n"))
    }

    func testMergeAppListsIncludesMissingThirdPartyAppsAndWrappedNames() {
        let scrcpyOut = """
        [server] INFO: List of apps:
         * Camera                         com.sec.android.app.camera
         * Live Transcribe & Sound Notifications
                                          com.google.audio.scribe
         - Chrome                         com.android.chrome
         - Amap                           com.autonavi.minimap
        """
        let pmOut = """
        package:com.android.chrome
        package:com.tencent.mm
        """

        let merged = AdbService.mergeAppLists(
            scrcpyListOutput: scrcpyOut,
            pmThirdPartyOutput: pmOut,
            customNames: [:]
        )

        let byPkg = Dictionary(uniqueKeysWithValues: merged.map { ($0.packageName, $0) })
        XCTAssertEqual(byPkg["com.sec.android.app.camera"]?.isSystem, true)
        XCTAssertEqual(byPkg["com.google.audio.scribe"]?.englishName, "Live Transcribe & Sound Notifications")
        XCTAssertEqual(byPkg["com.autonavi.minimap"]?.displayName, "高德地图")
        XCTAssertEqual(byPkg["com.tencent.mm"]?.displayName, "微信")
        XCTAssertEqual(byPkg["com.tencent.mm"]?.isSystem, false)
        XCTAssertTrue(byPkg["com.tencent.mm"]?.matches(query: "微信") == true)
        XCTAssertTrue(byPkg["com.autonavi.minimap"]?.matches(query: "amap") == true)
    }

    func testScrcpyLauncherArgumentBuilder() {
        let app = PhoneApp(packageName: "com.tencent.mm", englishName: "WeChat", customName: "微信")
        let settings = AppSettings(
            muteAudio: false,
            dpi: 560,
            restartOnLaunch: true,
            keepAppOnClose: false,
            performancePreset: .balanced,
            maxFps: 45,
            usbBitrateMbps: 8,
            wifiBitrateMbps: 5,
            landscapeResolution: .fhd1080,
            dexResolution: .fhd1080,
            stayAwake: false
        )

        let portraitArgs = ScrcpyLauncher.buildAppArguments(
            serial: "R5CX1234567",
            app: app,
            settings: settings,
            landscape: false,
            transport: .usb,
            noPowerOn: true
        )
        XCTAssertTrue(portraitArgs.contains("--new-display=/560"))
        XCTAssertTrue(portraitArgs.contains("--max-size=1600"))
        XCTAssertTrue(portraitArgs.contains("--no-vd-system-decorations"))
        XCTAssertTrue(portraitArgs.contains("--start-app=+com.tencent.mm"))
        XCTAssertTrue(portraitArgs.contains("--mouse=sdk"))
        XCTAssertTrue(portraitArgs.contains("--display-ime-policy=local"))
        XCTAssertTrue(portraitArgs.contains("--max-fps=45"))
        XCTAssertTrue(portraitArgs.contains("--video-bit-rate=8M"))
        XCTAssertTrue(portraitArgs.contains("--no-power-on"))
        XCTAssertTrue(portraitArgs.contains("--no-clipboard-autosync"))
        XCTAssertFalse(portraitArgs.contains("--stay-awake"))
        XCTAssertFalse(portraitArgs.contains("--no-vd-destroy-content"))
        XCTAssertFalse(portraitArgs.contains("--no-audio"))

        let secondWindowArgs = ScrcpyLauncher.buildAppArguments(
            serial: "R5CX1234567",
            app: app,
            settings: settings,
            landscape: false,
            transport: .usb,
            suppressAudio: true
        )
        XCTAssertTrue(secondWindowArgs.contains("--no-audio"))

        var wifiSettings = AppSettings(
            muteAudio: true,
            dpi: 480,
            restartOnLaunch: false,
            keepAppOnClose: true,
            landscapeResolution: .hd720,
            stayAwake: true
        )
        wifiSettings.applyPreset(.powerSaver)

        let wifiLandscape = ScrcpyLauncher.buildAppArguments(
            serial: "192.168.1.8:41000",
            app: app,
            settings: wifiSettings,
            landscape: true,
            transport: .wifi
        )
        XCTAssertTrue(wifiLandscape.contains("--new-display=1280x720/200"))
        XCTAssertFalse(wifiLandscape.contains(where: { $0.hasPrefix("--max-size=") }))
        XCTAssertTrue(wifiLandscape.contains("--start-app=com.tencent.mm"))
        XCTAssertTrue(wifiLandscape.contains("--display-ime-policy=local"))
        XCTAssertTrue(wifiLandscape.contains("--max-fps=30"))
        XCTAssertTrue(wifiLandscape.contains("--video-bit-rate=3M"))
        XCTAssertTrue(wifiLandscape.contains("--video-buffer=50"))
        XCTAssertTrue(wifiLandscape.contains("--no-audio"))
        XCTAssertTrue(wifiLandscape.contains("--no-vd-destroy-content"))
        XCTAssertFalse(wifiLandscape.contains("--stay-awake"))

        var powerSaverWithAudio = wifiSettings
        powerSaverWithAudio.muteAudio = false
        let powerSaverAudioArgs = ScrcpyLauncher.buildAppArguments(
            serial: "R5CX1234567",
            app: app,
            settings: powerSaverWithAudio,
            landscape: false,
            transport: .usb
        )
        XCTAssertTrue(powerSaverAudioArgs.contains("--max-size=1280"))
        XCTAssertTrue(powerSaverAudioArgs.contains("--audio-bit-rate=64K"))
        XCTAssertFalse(powerSaverAudioArgs.contains("--no-audio"))

        let dexArgs = ScrcpyLauncher.buildDeXArguments(
            serial: "R5CX1234567",
            settings: wifiSettings,
            transport: .usb,
            noPowerOn: true
        )
        XCTAssertTrue(dexArgs.contains("--new-display=1920x1080/160"))
        XCTAssertTrue(dexArgs.contains("--display-ime-policy=local"))
        XCTAssertTrue(dexArgs.contains("--max-fps=30"))
        XCTAssertTrue(dexArgs.contains("--video-bit-rate=4M"))
        XCTAssertTrue(dexArgs.contains("--stay-awake"))
        XCTAssertTrue(dexArgs.contains("--no-power-on"))

        let scriptArgs = ScrcpyLauncher.buildDexScriptArguments(
            dexPath: "/usr/local/bin/dex",
            settings: wifiSettings,
            transport: .usb,
            noPowerOn: true
        )
        XCTAssertTrue(scriptArgs.contains("--res"))
        XCTAssertTrue(scriptArgs.contains("1920x1080"))
        XCTAssertTrue(scriptArgs.contains("--usb"))
        XCTAssertTrue(scriptArgs.contains("--display-ime-policy=local"))
        XCTAssertTrue(scriptArgs.contains("--max-fps=30"))
        XCTAssertTrue(scriptArgs.contains("--no-power-on"))
        XCTAssertFalse(scriptArgs.contains("--cjk"))
        XCTAssertFalse(scriptArgs.contains("--no-cjk"))

        let mirrorArgs = ScrcpyLauncher.buildMirrorArguments(
            serial: "R5CX1234567",
            deviceName: "Galaxy S24+",
            settings: wifiSettings,
            transport: .usb
        )
        XCTAssertTrue(mirrorArgs.contains("--window-title=Galaxy S24+ (Mirror)"))
        XCTAssertTrue(mirrorArgs.contains("--max-size=1280"))
        XCTAssertTrue(mirrorArgs.contains("--max-fps=30"))
        XCTAssertTrue(mirrorArgs.contains("--video-bit-rate=4M"))
        XCTAssertTrue(mirrorArgs.contains("--no-audio"))
        XCTAssertFalse(mirrorArgs.contains("--new-display"))
    }

    func testApkIconExtractorRanking() {
        let entries = [
            "res/mipmap-hdpi-v4/ic_launcher.png",
            "res/mipmap-xxxhdpi-v4/ic_launcher_round.webp",
            "res/mipmap-xxhdpi-v4/ic_launcher.png",
            "res/drawable-xxxhdpi/ic_launcher_background.png",
            "res/drawable-xhdpi/btn_bg.9.png"
        ]
        let ranked = ApkIconExtractor.rankIconEntries(entries)
        XCTAssertEqual(ranked.first, "res/mipmap-xxxhdpi-v4/ic_launcher_round.webp")
        XCTAssertFalse(ranked.contains("res/drawable-xhdpi/btn_bg.9.png"))

        let pmPath = """
        package:/data/app/~~abc/com.example-xyz/split_config.arm64_v8a.apk
        package:/data/app/~~abc/com.example-xyz/base.apk
        """
        XCTAssertEqual(ApkIconExtractor.parseBaseApkPath(pmPath), "/data/app/~~abc/com.example-xyz/base.apk")
    }

    func testConfigBridgeReadWrite() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let bridge = ConfigBridge(configDir: tmp)
        bridge.setConfigValue(key: "DEX_APP_DPI", value: "560")
        bridge.setConfigValue(key: "DEX_APP_AUDIO", value: "0")

        let settings = bridge.loadSettings()
        XCTAssertEqual(settings.dpi, 560)
        XCTAssertTrue(settings.muteAudio)
        XCTAssertTrue(settings.autoSwitchAsciiInput)

        bridge.saveGuiState(GuiState(pinnedPackages: ["com.tencent.mm"], customNames: ["com.tencent.mm": "微信"]))
        let loadedGui = bridge.loadGuiState()
        XCTAssertEqual(loadedGui.pinnedPackages, ["com.tencent.mm"])
        XCTAssertEqual(loadedGui.customNames["com.tencent.mm"], "微信")
    }

    func testBinaryStringPoolUTF8Decoding() {
        // Minimal UTF-8 StringPool with 2 strings: "application" and "res/4x.webp"
        var chunk = Data()
        func appendU16(_ v: UInt16) {
            chunk.append(UInt8(v & 0xFF))
            chunk.append(UInt8((v >> 8) & 0xFF))
        }
        func appendU32(_ v: UInt32) {
            chunk.append(UInt8(v & 0xFF))
            chunk.append(UInt8((v >> 8) & 0xFF))
            chunk.append(UInt8((v >> 16) & 0xFF))
            chunk.append(UInt8((v >> 24) & 0xFF))
        }

        let s0 = Data([11, 11] + Array("application".utf8) + [0])
        let s1 = Data([11, 11] + Array("res/4x.webp".utf8) + [0])
        let stringsStart: UInt32 = 28 + 8 // header + 2 offsets
        let totalSize: UInt32 = stringsStart + UInt32(s0.count + s1.count)

        appendU16(0x0001) // RES_STRING_POOL_TYPE
        appendU16(28)     // headerSize
        appendU32(totalSize)
        appendU32(2)      // stringCount
        appendU32(0)      // styleCount
        appendU32(0x100)  // UTF-8 flag
        appendU32(stringsStart)
        appendU32(0)      // stylesStart
        appendU32(0)      // offset 0
        appendU32(UInt32(s0.count)) // offset 1
        chunk.append(s0)
        chunk.append(s1)

        let parsed = AndroidBinaryResourceParser.parseStringPool(data: chunk, chunkOffset: 0, chunkSize: chunk.count)
        XCTAssertEqual(parsed, ["application", "res/4x.webp"])
    }

    func testAppCloseBehaviorDefaultsMigrationAndFlags() throws {
        // Default: close UI only (do not pass --no-vd-destroy-content, do not force-stop)
        let defaultSettings = AppSettings()
        XCTAssertEqual(defaultSettings.appCloseBehavior, .closeUIOnly)
        XCTAssertFalse(defaultSettings.keepAppOnClose)
        XCTAssertFalse(defaultSettings.shouldForceStopOnClose)

        // Legacy JSON without `appCloseBehavior`
        let legacyKeepFalse = Data(#"{"keepAppOnClose":false}"#.utf8)
        let decodedDefault = try JSONDecoder().decode(AppSettings.self, from: legacyKeepFalse)
        XCTAssertEqual(decodedDefault.appCloseBehavior, .closeUIOnly)
        XCTAssertFalse(decodedDefault.shouldForceStopOnClose)

        let legacyKeepTrue = Data(#"{"keepAppOnClose":true}"#.utf8)
        let decodedMove = try JSONDecoder().decode(AppSettings.self, from: legacyKeepTrue)
        XCTAssertEqual(decodedMove.appCloseBehavior, .moveToPhone)
        XCTAssertTrue(decodedMove.keepAppOnClose)
        XCTAssertFalse(decodedMove.shouldForceStopOnClose)

        // Explicit forceStop persists round-trip and is not clobbered by keepAppOnClose = false
        var forceStopSettings = AppSettings(appCloseBehavior: .forceStop)
        XCTAssertTrue(forceStopSettings.shouldForceStopOnClose)
        XCTAssertFalse(forceStopSettings.keepAppOnClose)
        forceStopSettings.keepAppOnClose = false
        XCTAssertEqual(forceStopSettings.appCloseBehavior, .forceStop)

        let encoded = try JSONEncoder().encode(forceStopSettings)
        let decodedForce = try JSONDecoder().decode(AppSettings.self, from: encoded)
        XCTAssertEqual(decodedForce.appCloseBehavior, .forceStop)
        XCTAssertTrue(decodedForce.shouldForceStopOnClose)
    }

    func testDisplayPowerPacketAndVersionParsing() {
        XCTAssertEqual(ScrcpyDisplayPowerService.buildDisplayPowerPacket(on: false), [0x0A, 0x00])
        XCTAssertEqual(ScrcpyDisplayPowerService.buildDisplayPowerPacket(on: true), [0x0A, 0x01])
        XCTAssertEqual(
            ScrcpyDisplayPowerService.parseScrcpyVersion("scrcpy 5.0.1 <https://github.com/Genymobile/scrcpy>\n"),
            "5.0.1"
        )
        XCTAssertNil(ScrcpyDisplayPowerService.parseScrcpyVersion("unknown tool"))

        let args = ScrcpyDisplayPowerService.buildServerArguments(
            serial: "R5CX22TBNYT",
            version: "5.0.1",
            scid: "1234abcd",
            clipboardAutosync: true
        )
        XCTAssertTrue(args.contains("cleanup=true"))
        XCTAssertTrue(args.contains("power_on=false"))
        XCTAssertTrue(args.contains("video=false"))
        XCTAssertTrue(args.contains("audio=false"))
        XCTAssertTrue(args.contains("control=true"))
        XCTAssertTrue(args.contains("clipboard_autosync=true"))
    }

    func testDisplayPowerStateParsing() {
        // Awake + SurfaceFlinger Off (scrcpy Cmd+O) => screen is OFF
        XCTAssertFalse(
            AdbService.parseIsScreenOn(
                surfaceFlingerOutput: "  powerMode=Off (0)\n",
                powerOutput: "  mWakefulness=Awake\n"
            )
        )
        // Awake + SurfaceFlinger Normal => screen is ON
        XCTAssertTrue(
            AdbService.parseIsScreenOn(
                surfaceFlingerOutput: "  powerMode=Normal (2)\n",
                powerOutput: "  mWakefulness=Awake\n"
            )
        )
        // System Asleep => screen is OFF even if SurfaceFlinger output is empty
        XCTAssertFalse(
            AdbService.parseIsScreenOn(
                surfaceFlingerOutput: "",
                powerOutput: "  mWakefulness=Asleep\n"
            )
        )
    }

    func testPerformanceMetricsParsing() {
        let s1 = AdbService.parseProcStatCpu("cpu  1000 100 400 8000 500 0 0 0 0 0\n")
        let s2 = AdbService.parseProcStatCpu("cpu  1200 100 500 8600 600 0 0 0 0 0\n")
        XCTAssertNotNil(s1)
        XCTAssertNotNil(s2)
        // deltaTotal = 1000, deltaIdle = 700 => busy = 300 => 30%
        XCTAssertEqual(AdbService.computeCpuPercent(previous: s1!, current: s2!), 30)

        let topOut = """
        Tasks: 412 total,   1 running, 411 sleeping
        Mem:  11744051K total,  7000000K used
        800%cpu  120%user   0%nice   80%sys 600%idle   0%iow   0%irq   0%sirq   0%host
        """
        XCTAssertEqual(AdbService.parseTopCpuPercent(topOut), 25)

        let memOut = """
        MemTotal:       12288000 kB
        MemFree:          512000 kB
        MemAvailable:    4915200 kB
        """
        let mem = AdbService.parseMemInfo(memOut)
        XCTAssertEqual(mem?.totalMB, 12000)
        XCTAssertEqual(mem?.usedMB, 7200)
        XCTAssertEqual(mem?.percent, 60)

        XCTAssertEqual(AdbService.parseBatteryTemperature("  level: 85\n  temperature: 342\n"), 34.2)
        XCTAssertEqual(AdbService.parseLoadAvgCpuPercent(loadavgOutput: "2.00 1.85 1.50 1/412 1234\n", coreCountOutput: "8\n"), 25)
    }

    func testSettingsPersistenceAndIcnsBuilder() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let bridge = ConfigBridge(configDir: tmp)
        var s = AppSettings()
        s.applyPreset(.powerSaver)
        s.homeLayout.showCpu = false
        s.singleInstance = false
        s.refreshIntervalSeconds = 10
        bridge.saveSettings(s, pinnedPackages: ["com.tencent.mm"], customNames: ["com.tencent.mm": "微信"])

        let reloaded = bridge.loadSettings()
        XCTAssertEqual(reloaded.performancePreset, .powerSaver)
        XCTAssertEqual(reloaded.maxFps, 30)
        XCTAssertEqual(reloaded.usbBitrateMbps, 4)
        XCTAssertFalse(reloaded.homeLayout.showCpu)
        XCTAssertFalse(reloaded.singleInstance)
        XCTAssertEqual(reloaded.refreshIntervalSeconds, 10)

        let dummyPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let icns = AppWrapperBuilder.buildICNS(fromPNG: dummyPNG)
        XCTAssertNotNil(icns)
        XCTAssertEqual(String(data: icns!.prefix(4), encoding: .ascii), "icns")

        // Real 1x1 PNG so NSImage can decode and composite the Dock phone badge
        let realPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let badgedIcns = AppWrapperBuilder.buildICNS(fromPNG: realPNG, addPhoneBadge: true)
        XCTAssertNotNil(badgedIcns)
        XCTAssertGreaterThan(badgedIcns!.count, realPNG.count + 16)
    }

    func testShellRunnerDoesNotHangWhenDaemonInheritsPipe() async {
        let start = Date()
        let res = await ShellRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "echo ready; (sleep 3) &"],
            timeout: 5
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(res.exitCode, 0)
        XCTAssertFalse(res.timedOut)
        XCTAssertTrue(res.stdout.contains("ready"))
        XCTAssertLessThan(elapsed, 1.5)
    }

    func testMacInputSourceAsciiLayoutDetection() {
        XCTAssertTrue(MacInputSourceService.isAsciiLayoutID("com.apple.keylayout.ABC"))
        XCTAssertTrue(MacInputSourceService.isAsciiLayoutID("com.apple.keylayout.US"))
        XCTAssertFalse(MacInputSourceService.isAsciiLayoutID("com.apple.inputmethod.SCIM.ITABC"))
        XCTAssertFalse(MacInputSourceService.isAsciiLayoutID("com.sogou.inputmethod.sogou.pinyin"))
    }

    func testOnScreenWindowPIDMatching() {
        let windows: [[String: Any]] = [
            [kCGWindowOwnerPID as String: Int32(101), kCGWindowLayer as String: 25],
            [kCGWindowOwnerPID as String: Int32(202), kCGWindowLayer as String: 0]
        ]
        XCTAssertFalse(ScrcpyLauncher.hasOnScreenWindow(pid: 101, inWindowList: windows))
        XCTAssertTrue(ScrcpyLauncher.hasOnScreenWindow(pid: 202, inWindowList: windows))
        XCTAssertFalse(ScrcpyLauncher.hasOnScreenWindow(pid: 999, inWindowList: windows))
    }

    func testAdbFileServiceShellQuoteAndNormalizePath() {
        XCTAssertEqual(AdbFileService.shellQuote("hello world"), "'hello world'")
        XCTAssertEqual(AdbFileService.shellQuote("it's a $test"), "'it'\\''s a $test'")
        XCTAssertEqual(AdbFileService.shellQuote("/sdcard/文档 (1)/照片.jpg"), "'/sdcard/文档 (1)/照片.jpg'")

        XCTAssertEqual(AdbFileService.normalizeRemotePath(""), "/sdcard")
        XCTAssertEqual(AdbFileService.normalizeRemotePath("sdcard//Download/"), "/sdcard/Download")
        XCTAssertEqual(AdbFileService.normalizeRemotePath("/"), "/")
        XCTAssertEqual(AdbFileService.directoryListingTarget("/sdcard"), "/sdcard/")
        XCTAssertEqual(AdbFileService.directoryListingTarget("/"), "/")
        XCTAssertEqual(AdbFileService.joinRemotePath("/sdcard/Download/", "/测试 文件.pdf"), "/sdcard/Download/测试 文件.pdf")
        XCTAssertEqual(AdbFileService.parentRemotePath(of: "/sdcard/Download/a.txt"), "/sdcard/Download")
        XCTAssertEqual(AdbFileService.parentRemotePath(of: "/sdcard"), "/")
    }

    func testParseDirectoryListing() {
        let output = """
        total 24
        drwxrwx--- 2 u0_a123 media_rw 4096 2026-11-20 14:30:12.000000000 +0800 .
        drwxrwx--- 8 u0_a123 media_rw 4096 2026-11-20 14:30:12.000000000 +0800 ..
        -rw-rw---- 1 u0_a123 media_rw 1024 2026-11-21 09:15:00.000000000 +0800 .hidden_note
        drwxrwx--- 2 u0_a123 media_rw 4096 2026-11-21 09:15:00.000000000 +0800 我的文档
        -rw-rw---- 1 u0_a123 media_rw 2048576 2026-11-22 18:05:30.123456789 +0800 vacation photo.jpg
        lrwxrwxrwx 1 root root 19 2026-11-22 10:00 latest -> /sdcard/Download/v2.apk
        -rw-r--r-- 1 u0_a123 media_rw 512 Nov 23 12:40 readme.txt
        """

        let visible = AdbFileService.parseDirectoryListing(output, basePath: "/sdcard/Download", showHidden: false)
        XCTAssertEqual(visible.map(\.name), ["我的文档", "latest", "readme.txt", "vacation photo.jpg"])
        XCTAssertTrue(visible[0].isDirectory)
        XCTAssertEqual(visible[0].path, "/sdcard/Download/我的文档")
        XCTAssertTrue(visible[1].isSymlink)
        XCTAssertFalse(visible[1].isDirectory)
        XCTAssertEqual(visible[3].sizeBytes, 2_048_576)
        XCTAssertNotNil(visible[3].modifiedDate)

        let withHidden = AdbFileService.parseDirectoryListing(output, basePath: "/sdcard/Download", showHidden: true)
        XCTAssertTrue(withHidden.contains(where: { $0.name == ".hidden_note" }))
    }

    func testParseAdbProgress() {
        XCTAssertEqual(AdbFileService.parseAdbProgress("[  0%] /sdcard/Download/a.bin"), 0.0)
        XCTAssertEqual(AdbFileService.parseAdbProgress("[ 45%] /sdcard/Download/a.bin"), 0.45)
        XCTAssertEqual(AdbFileService.parseAdbProgress("[ 12%] ...\r[ 78%] ...\r[100%] /sdcard/Download/a.bin"), 1.0)
        XCTAssertNil(AdbFileService.parseAdbProgress("1 file pushed, 0 skipped."))
    }

    func testParseStorageInfo() {
        let dfOutput = """
        Filesystem       1K-blocks     Used Available Use% Mounted on
        /dev/fuse        235610112 98123456 137486656  42% /storage/emulated
        """
        let info = AdbFileService.parseStorageInfo(dfOutput)
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.totalBytes, 235_610_112 * 1024)
        XCTAssertEqual(info?.usedBytes, 98_123_456 * 1024)
        XCTAssertEqual(info?.availableBytes, 137_486_656 * 1024)
        XCTAssertEqual(info?.usageRatio ?? 0, Double(98_123_456) / Double(235_610_112), accuracy: 0.0001)
    }

    func testPhoneFileItemHelpers() {
        let jpg = PhoneFileItem(name: "IMG_001.JPG", path: "/sdcard/DCIM/IMG_001.JPG", isDirectory: false, sizeBytes: 1536)
        XCTAssertTrue(jpg.isMediaFile)
        XCTAssertTrue(jpg.isImageFile)
        XCTAssertFalse(jpg.isApk)
        XCTAssertFalse(jpg.formattedSize.isEmpty)

        let mp4 = PhoneFileItem(name: "clip.mp4", path: "/sdcard/DCIM/clip.mp4", isDirectory: false, sizeBytes: 4096)
        XCTAssertTrue(mp4.isMediaFile)
        XCTAssertFalse(mp4.isImageFile)

        let apk = PhoneFileItem(name: "app-release.apk", path: "/sdcard/Download/app-release.apk", isDirectory: false, sizeBytes: 42_000_000)
        XCTAssertTrue(apk.isApk)
        XCTAssertFalse(apk.isMediaFile)
        XCTAssertFalse(apk.isImageFile)

        let dir = PhoneFileItem(name: "DCIM", path: "/sdcard/DCIM", isDirectory: true)
        XCTAssertFalse(dir.isMediaFile)
        XCTAssertFalse(dir.isImageFile)
        XCTAssertFalse(dir.isApk)
        XCTAssertEqual(dir.formattedSize, "--")

        XCTAssertEqual(PhoneShortcutFolder.standardFolders.map(\.title), ["下载", "相册", "内部存储"])
    }

    func testCustomFileShortcutsPersistenceAndThumbnailService() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-shortcuts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let bridge = ConfigBridge(configDir: tmp)
        let custom = [
            PhoneShortcutFolder(title: "项目资料", path: "/sdcard/Work", systemImage: "folder", isCustom: true)
        ]
        bridge.saveCustomFileShortcuts(custom)
        let loaded = bridge.loadCustomFileShortcuts()
        XCTAssertEqual(loaded, custom)
        XCTAssertTrue(loaded.first?.isCustom == true)

        let item = PhoneFileItem(
            name: "sample.png",
            path: "/sdcard/DCIM/sample.png",
            isDirectory: false,
            sizeBytes: 100,
            modifiedDate: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let k1 = PhoneThumbnailService.cacheKey(serial: "ABC", item: item)
        let k2 = PhoneThumbnailService.cacheKey(serial: "ABC", item: item)
        XCTAssertEqual(k1, k2)
        XCTAssertEqual(k1.count, 64)

        let pngData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let imgURL = tmp.appendingPathComponent("sample.png")
        try pngData.write(to: imgURL)

        let jpegThumb = PhoneThumbnailService.makeThumbnailJPEGData(from: imgURL, maxPixelSize: 80)
        XCTAssertNotNil(jpegThumb)
        XCTAssertEqual(jpegThumb?.prefix(2), Data([0xFF, 0xD8]))
    }

    func testSetClipboardPacketAndUTF8Truncation() {
        let packet = ScrcpyDisplayPowerService.buildSetClipboardPacket(
            text: "验证码123",
            sequence: 0x0102030405060708,
            paste: false
        )
        let expectedUTF8 = Array("验证码123".utf8) // 3 * 3 + 3 = 12 bytes
        XCTAssertEqual(packet.count, 14 + expectedUTF8.count)
        XCTAssertEqual(packet[0], 0x09)
        XCTAssertEqual(Array(packet[1...8]), [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        XCTAssertEqual(packet[9], 0x00)
        XCTAssertEqual(Array(packet[10...13]), [0x00, 0x00, 0x00, UInt8(expectedUTF8.count)])
        XCTAssertEqual(Array(packet[14...]), expectedUTF8)

        // Multi-byte UTF-8 boundary check: "你好🚀" is 3 + 3 + 4 = 10 bytes.
        // Truncating at 8 bytes must keep "你好" (6 bytes) without splitting the 4-byte emoji.
        let truncated = ScrcpyDisplayPowerService.truncateUTF8("你好🚀", maxBytes: 8)
        XCTAssertEqual(String(data: truncated, encoding: .utf8), "你好")
    }

    func testDecodeDeviceMessagesStreamingAndFragmentation() throws {
        let textBytes = Array("Hello 跨端剪贴板 🎉".utf8)
        var fullStream = Data()

        // Frame 1: TYPE_CLIPBOARD (0x00)
        fullStream.append(0x00)
        var lenBE = UInt32(textBytes.count).bigEndian
        withUnsafeBytes(of: &lenBE) { fullStream.append(contentsOf: $0) }
        fullStream.append(contentsOf: textBytes)

        // Frame 2: TYPE_ACK_CLIPBOARD (0x01)
        fullStream.append(0x01)
        var seqBE = UInt64(42).bigEndian
        withUnsafeBytes(of: &seqBE) { fullStream.append(contentsOf: $0) }

        // Frame 3: TYPE_UHID_OUTPUT (0x02)
        fullStream.append(contentsOf: [0x02, 0x00, 0x07, 0x00, 0x02, 0xAA, 0xBB])

        // Feed first 7 bytes (partial Frame 1)
        var buffer = Data(fullStream.prefix(7))
        let firstPass = try ScrcpyDisplayPowerService.decodeDeviceMessages(from: &buffer)
        XCTAssertTrue(firstPass.isEmpty)
        XCTAssertEqual(buffer.count, 7)

        // Feed remaining bytes + 2 trailing bytes of a next partial clipboard frame
        buffer.append(fullStream.dropFirst(7))
        buffer.append(contentsOf: [0x00, 0x00])

        let secondPass = try ScrcpyDisplayPowerService.decodeDeviceMessages(from: &buffer)
        XCTAssertEqual(secondPass, [
            .clipboard("Hello 跨端剪贴板 🎉"),
            .ackClipboard(42),
            .uhidOutput(id: 7, data: Data([0xAA, 0xBB]))
        ])
        // Trailing partial frame [0x00, 0x00] must remain untouched
        XCTAssertEqual(Array(buffer), [0x00, 0x00])

        // Unknown opcode throws protocol error
        var badBuffer = Data([0x7F, 0x00])
        XCTAssertThrowsError(try ScrcpyDisplayPowerService.decodeDeviceMessages(from: &badBuffer)) { err in
            XCTAssertEqual(err as? ScrcpyDeviceMessageDecodeError, .unknownMessageType(0x7F))
        }
    }

    func testClipboardEchoGuardAndPrivacyFiltering() {
        var guardState = ClipboardEchoGuard(echoWindowSeconds: 3.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        // Password manager & Finder file copy types must be ignored; web URL + plain text must pass
        XCTAssertTrue(ClipboardEchoGuard.shouldIgnoreMacPasteboardTypes(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        XCTAssertTrue(ClipboardEchoGuard.shouldIgnoreMacPasteboardTypes(["public.file-url", "public.utf8-plain-text"]))
        XCTAssertFalse(ClipboardEchoGuard.shouldIgnoreMacPasteboardTypes(["public.url", "public.utf8-plain-text"]))

        // Mac -> Phone push records text and blocks Android's immediate echo within window
        XCTAssertTrue(guardState.shouldPushFromMac(text: "mac-copy", changeCount: 10, rawTypes: ["public.utf8-plain-text"], now: t0))
        guardState.recordMacPush("mac-copy", now: t0)
        XCTAssertFalse(guardState.shouldAcceptFromPhone("mac-copy", currentMacText: "other", now: t0.addingTimeInterval(0.5)))
        XCTAssertTrue(guardState.shouldAcceptFromPhone("mac-copy", currentMacText: "other", now: t0.addingTimeInterval(4.0)))

        // Phone -> Mac write records changeCount and blocks Mac watcher from echoing back
        XCTAssertTrue(guardState.shouldAcceptFromPhone("phone-otp-8899", currentMacText: "mac-copy", now: t0))
        guardState.didWriteToMacPasteboard("phone-otp-8899", newChangeCount: 11, now: t0)
        XCTAssertFalse(guardState.shouldPushFromMac(text: "phone-otp-8899", changeCount: 11, rawTypes: ["public.utf8-plain-text"], now: t0))
        // Even if a clipboard manager bumps changeCount to 12 within 3s with same text, suppress echo
        XCTAssertFalse(guardState.shouldPushFromMac(text: "phone-otp-8899", changeCount: 12, rawTypes: ["public.utf8-plain-text"], now: t0.addingTimeInterval(0.4)))
        // Genuine re-copy after echo window passes
        XCTAssertTrue(guardState.shouldPushFromMac(text: "phone-otp-8899", changeCount: 13, rawTypes: ["public.utf8-plain-text"], now: t0.addingTimeInterval(4.0)))
    }

    func testClipboardSettingsAndLauncherFlags() {
        let app = PhoneApp(packageName: "com.tencent.mm", englishName: "WeChat", customName: "微信")
        var settings = AppSettings()
        XCTAssertEqual(settings.clipboardSyncMode, .bidirectional)

        let bidirArgs = ScrcpyLauncher.buildAppArguments(
            serial: "R5CX1234567",
            app: app,
            settings: settings,
            landscape: false,
            transport: .usb
        )
        XCTAssertTrue(bidirArgs.contains("--shortcut-mod=lsuper,rsuper"))
        // DexBar's control channel handles bidirectional clipboard sync centrally,
        // so individual scrcpy windows always disable duplicate clipboard autosync.
        XCTAssertTrue(bidirArgs.contains("--no-clipboard-autosync"))

        settings.clipboardSyncMode = .disabled
        let disabledArgs = ScrcpyLauncher.buildAppArguments(
            serial: "R5CX1234567",
            app: app,
            settings: settings,
            landscape: false,
            transport: .usb
        )
        XCTAssertTrue(disabledArgs.contains("--no-clipboard-autosync"))

        let dexScriptArgs = ScrcpyLauncher.buildDexScriptArguments(
            dexPath: "/usr/local/bin/dex",
            settings: settings,
            transport: .usb
        )
        XCTAssertTrue(dexScriptArgs.contains("--shortcut-mod=lsuper,rsuper"))
        XCTAssertTrue(dexScriptArgs.contains("--no-clipboard-autosync"))
    }

    func testLauncherFilteringAndAppNameResolution() {
        let scrcpyOut = """
         * Camera                         com.sec.android.app.camera
         * Background Service             com.example.nolauncher
         - Chrome                         com.android.chrome
        """
        let launcherOut = """
        3 activities found:
          Activity #0:
            priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true
            com.sec.android.app.camera/.Camera
          Activity #1:
            priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true
            com.twitter.android/com.x.android.main.MainActivity
          Activity #2:
            priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true
            com.example.cachedapp/.MainActivity
        """

        let merged = AdbService.mergeAppLists(
            scrcpyListOutput: scrcpyOut,
            launcherOutput: launcherOut,
            customNames: [:],
            cachedAppNames: ["com.example.cachedapp": "Cached App"]
        )
        let byPkg = Dictionary(uniqueKeysWithValues: merged.map { ($0.packageName, $0) })

        XCTAssertNil(byPkg["com.example.nolauncher"])
        XCTAssertNil(byPkg["com.android.chrome"])
        XCTAssertEqual(byPkg["com.sec.android.app.camera"]?.displayName, "Camera")
        XCTAssertEqual(byPkg["com.twitter.android"]?.displayName, "X")
        XCTAssertEqual(byPkg["com.example.cachedapp"]?.displayName, "Cached App")
    }

    func testSplitApkPathsAndVectorSvgPathParser() {
        let pmPath = """
        package:/data/app/~~abc/com.twitter.android-xyz/base.apk
        package:/data/app/~~abc/com.twitter.android-xyz/split_config.arm64_v8a.apk
        package:/data/app/~~abc/com.twitter.android-xyz/split_config.en.apk
        package:/data/app/~~abc/com.twitter.android-xyz/split_config.xxhdpi.apk
        package:/data/app/~~abc/com.twitter.android-xyz/split_config.xxxhdpi.apk
        package:/data/app/~~abc/com.twitter.android-xyz/split_chrome.apk
        """
        let parsed = ApkIconExtractor.parseApkPaths(pmPath)
        XCTAssertEqual(parsed?.base, "/data/app/~~abc/com.twitter.android-xyz/base.apk")
        XCTAssertEqual(parsed?.splits, [
            "/data/app/~~abc/com.twitter.android-xyz/split_config.xxxhdpi.apk",
            "/data/app/~~abc/com.twitter.android-xyz/split_config.xxhdpi.apk",
            "/data/app/~~abc/com.twitter.android-xyz/split_chrome.apk"
        ])

        let cgPath = ApkIconExtractor.buildCGPath(fromSvgPathData: "M10,10 L90,10 C95,10 95,20 90,20 A10,10 0 0,1 80,30 Z")
        XCTAssertNotNil(cgPath)
        XCTAssertFalse(cgPath?.isEmpty ?? true)
    }

    func testHomeLayoutShowLandscapeToggleDefaultsAndPersistence() throws {
        // Legacy JSON without showLandscapeToggle should default to true
        let legacyJSON = """
        {"showPerformanceStrip":true,"showCpu":true,"showMemory":true,"showTemperature":true,"showSleepToggle":true,"showScreenPowerButton":true,"showPinnedApps":true}
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(HomeLayoutSettings.self, from: legacyJSON)
        XCTAssertTrue(decodedLegacy.showLandscapeToggle)

        // Explicit false should round-trip cleanly
        var custom = HomeLayoutSettings()
        custom.showLandscapeToggle = false
        let encoded = try JSONEncoder().encode(custom)
        let decodedCustom = try JSONDecoder().decode(HomeLayoutSettings.self, from: encoded)
        XCTAssertFalse(decodedCustom.showLandscapeToggle)
    }

    func testScrcpyLauncherOrientationToggleArguments() {
        let app = PhoneApp(packageName: "tv.danmaku.bili", englishName: "Bilibili", customName: "哔哩哔哩")
        let settings = AppSettings(
            dpi: 560,
            restartOnLaunch: true,
            performancePreset: .balanced,
            landscapeResolution: .fhd1080
        )

        let landscapeArgs = ScrcpyLauncher.buildAppArguments(
            serial: "R5CX1234567",
            app: app,
            settings: settings,
            landscape: true,
            forceRestart: false,
            transport: .usb,
            noPowerOn: true
        )
        XCTAssertTrue(landscapeArgs.contains("--new-display=1920x1080/240"))
        XCTAssertTrue(landscapeArgs.contains("--start-app=tv.danmaku.bili"))
        XCTAssertFalse(landscapeArgs.contains("--start-app=+tv.danmaku.bili"))
        XCTAssertFalse(landscapeArgs.contains(where: { $0.hasPrefix("--max-size=") }))

        let portraitArgs = ScrcpyLauncher.buildAppArguments(
            serial: "R5CX1234567",
            app: app,
            settings: settings,
            landscape: false,
            forceRestart: false,
            transport: .usb,
            noPowerOn: true
        )
        XCTAssertTrue(portraitArgs.contains("--new-display=/560"))
        XCTAssertTrue(portraitArgs.contains("--max-size=1600"))
        XCTAssertTrue(portraitArgs.contains("--start-app=tv.danmaku.bili"))
        XCTAssertFalse(portraitArgs.contains("--start-app=+tv.danmaku.bili"))
    }

    func testParseScrcpyVirtualDisplayIDs() {
        let output = """
          mViewports=[DisplayViewport{type=INTERNAL, valid=true, isActive=true, displayId=0, uniqueId='local:4630946662957460867'}, DisplayViewport{type=VIRTUAL, valid=true, isActive=true, displayId=16, uniqueId='virtual:com.android.shell,2000,scrcpy,9', orientation=3}, DisplayViewport{type=VIRTUAL, valid=true, isActive=true, displayId=19, uniqueId='virtual:com.android.shell,2000,scrcpy,10', orientation=0}, DisplayViewport{type=VIRTUAL, valid=true, isActive=true, displayId=21, uniqueId='virtual:com.other.app,1000,cast,1'}]
        """
        let ids = AdbService.parseScrcpyVirtualDisplayIDs(output)
        XCTAssertEqual(ids, [16, 19])
    }

    func testPinnedAppsMaxCountAndTenItemPersistence() {
        XCTAssertEqual(GuiState.maxPinnedCount, 10)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-pinned-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let tenPackages = (1...10).map { "com.example.app\($0)" }
        let bridge = ConfigBridge(configDir: tmp)
        bridge.saveGuiState(GuiState(pinnedPackages: tenPackages, customNames: [:]))

        let loaded = bridge.loadGuiState()
        XCTAssertEqual(loaded.pinnedPackages.count, 10)
        XCTAssertEqual(loaded.pinnedPackages, tenPackages)
    }

    func testParseAndRestorePhoneRotationState() {
        let lockedPortrait = """
        ---ACCEL---
        0
        ---USER---
        0
        """
        let stateLocked = AdbService.parsePhoneRotationState(lockedPortrait)
        XCTAssertEqual(stateLocked, PhoneRotationState(accelerometerRotation: 0, userRotation: 0))
        XCTAssertTrue(stateLocked.hasAnyValue)
        XCTAssertEqual(
            AdbService.buildRestorePhoneRotationScript(stateLocked),
            "settings put system user_rotation 0; settings put system accelerometer_rotation 0"
        )

        let autoRotateOn = """
        ---ACCEL---
        1
        ---USER---
        null
        """
        let stateAuto = AdbService.parsePhoneRotationState(autoRotateOn)
        XCTAssertEqual(stateAuto, PhoneRotationState(accelerometerRotation: 1, userRotation: nil))
        XCTAssertEqual(
            AdbService.buildRestorePhoneRotationScript(stateAuto),
            "settings put system accelerometer_rotation 1"
        )

        let invalidOutput = """
        ---ACCEL---
        null
        ---USER---
        99
        """
        let stateInvalid = AdbService.parsePhoneRotationState(invalidOutput)
        XCTAssertEqual(stateInvalid, PhoneRotationState(accelerometerRotation: nil, userRotation: nil))
        XCTAssertFalse(stateInvalid.hasAnyValue)
        XCTAssertNil(AdbService.buildRestorePhoneRotationScript(stateInvalid))
    }

    func testParseMacNetworkServicesAndProxyEndpoint() {
        let servicesOutput = """
        An asterisk (*) denotes that a network service is disabled.
        Ethernet
        SAMSUNG_Android
        Thunderbolt Bridge
        Wi-Fi
        iPhone USB
        *USB 10/100/1000 LAN
        """
        let services = MacSystemProxyService.parseActiveNetworkServices(servicesOutput)
        XCTAssertEqual(services, ["Ethernet", "Wi-Fi"])

        let enabledOutput = """
        Enabled: Yes
        Server: 127.0.0.1
        Port: 7897
        Authenticated Proxy Enabled: 0
        """
        let ep = MacSystemProxyService.parseProxyEndpoint(enabledOutput)
        XCTAssertEqual(ep, MacProxyEndpoint(enabled: true, server: "127.0.0.1", port: 7897))

        let disabledOutput = """
        Enabled: No
        Server:
        Port: 0
        """
        let epOff = MacSystemProxyService.parseProxyEndpoint(disabledOutput)
        XCTAssertEqual(epOff, MacProxyEndpoint(enabled: false, server: "", port: 0))
    }

    func testUsbTetheringSettingsPersistenceAndLegacyDecode() throws {
        // Legacy gui.json without USB tethering fields should decode with safe defaults
        let legacyJSON = """
        {
          "muteAudio": false,
          "singleInstance": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decodedLegacy.autoUsbTethering)
        XCTAssertTrue(decodedLegacy.usbTetheringUsePhoneVpn)
        XCTAssertTrue(decodedLegacy.autoConfigureSystemProxy)
        XCTAssertEqual(decodedLegacy.usbProxyPort, 10808)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-tether-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bridge = ConfigBridge(configDir: tmp)
        var settings = AppSettings()
        settings.autoUsbTethering = true
        settings.usbTetheringUsePhoneVpn = false
        settings.autoConfigureSystemProxy = false
        settings.usbProxyPort = 10809
        bridge.saveSettings(settings, pinnedPackages: [], customNames: [:])

        let reloaded = bridge.loadSettings()
        XCTAssertTrue(reloaded.autoUsbTethering)
        XCTAssertFalse(reloaded.usbTetheringUsePhoneVpn)
        XCTAssertFalse(reloaded.autoConfigureSystemProxy)
        XCTAssertEqual(reloaded.usbProxyPort, 10809)
    }

    func testClassifyNetworkInterfaceAndParseProcNetDev() {
        XCTAssertEqual(AdbService.classifyNetworkInterface("wlan0"), .wifi)
        XCTAssertEqual(AdbService.classifyNetworkInterface("wlan1"), .wifi)
        XCTAssertEqual(AdbService.classifyNetworkInterface("rmnet_data7"), .cellular)
        XCTAssertEqual(AdbService.classifyNetworkInterface("rmnet0"), .cellular)
        XCTAssertEqual(AdbService.classifyNetworkInterface("ccmni0"), .cellular)
        XCTAssertEqual(AdbService.classifyNetworkInterface("wwan0"), .cellular)
        XCTAssertEqual(AdbService.classifyNetworkInterface("eth0"), .other)

        for excluded in ["lo", "tun0", "rmnet_ipa0", "rmnet_ctl0", "v4-rmnet_data7", "clat4", "dummy0", "p2p0", "wifi-aware0", "usb0", "epdg0"] {
            XCTAssertNil(AdbService.classifyNetworkInterface(excluded), "Expected \(excluded) to be excluded")
        }

        let procNetDev = """
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo: 1085494644  159187    0    0    0     0          0         0 1085494644  159187    0    0    0     0       0          0
        dummy0:       0       0    0    0    0     0          0         0     1260      18    0    0    0     0       0          0
         wlan0:   12000      20    0    0    0     0          0         0     4000      10    0    0    0     0       0          0
        rmnet_ipa0: 270105829  184523    0    0    0     0          0         0 117173603  183979    0    0    0     0       0          0
        rmnet_data2:   69000     157    0    0    0     0          0         0   107141     307    0    0    0     0       0          0
        rmnet_data7:3033454701  378112    0    2    0     0          0         0 114528015  297766    0    0    0     0       0          0
          tun0: 265779846  551793    0    0    0     0          0         0 265539008  551820    0    5    0     0       0          0
        """

        let sample = AdbService.parseProcNetDev(procNetDev)
        XCTAssertNotNil(sample)
        XCTAssertEqual(sample?.wifi, NetworkTrafficCounters(rxBytes: 12000, txBytes: 4000))
        XCTAssertEqual(sample?.cellular, NetworkTrafficCounters(rxBytes: 3_033_523_701, txBytes: 114_635_156))
        XCTAssertEqual(sample?.other, .zero)
        XCTAssertNil(AdbService.parseProcNetDev(""))
    }

    func testNetworkTrafficDeltaAndFormatting() throws {
        let prev = NetworkTrafficCounters(rxBytes: 1000, txBytes: 500)
        let curr = NetworkTrafficCounters(rxBytes: 3500, txBytes: 900)
        XCTAssertEqual(curr.delta(since: prev), NetworkTrafficCounters(rxBytes: 2500, txBytes: 400))

        // Counter reset should saturate at 0 instead of underflowing
        let reset = NetworkTrafficCounters(rxBytes: 100, txBytes: 50)
        XCTAssertEqual(reset.delta(since: curr), .zero)

        XCTAssertEqual(NetworkTrafficMetrics.formatSpeed(0), "0 B/s")
        XCTAssertEqual(NetworkTrafficMetrics.formatSpeed(512), "512 B/s")
        XCTAssertEqual(NetworkTrafficMetrics.formatSpeed(1536), "1.5 KB/s")
        XCTAssertEqual(NetworkTrafficMetrics.formatSpeed(256 * 1024), "256 KB/s")
        XCTAssertEqual(NetworkTrafficMetrics.formatSpeed(2.5 * 1024 * 1024), "2.5 MB/s")
        XCTAssertEqual(NetworkTrafficMetrics.formatBytes(512), "512 B")
        XCTAssertEqual(NetworkTrafficMetrics.formatBytes(2048), "2.0 KB")
        XCTAssertEqual(NetworkTrafficMetrics.formatBytes(15 * 1024 * 1024), "15.0 MB")
        XCTAssertEqual(NetworkTrafficMetrics.formatBytes(2 * 1024 * 1024 * 1024), "2.00 GB")

        // Legacy HomeLayoutSettings JSON without showNetworkTraffic should default to true
        let legacyLayout = try JSONDecoder().decode(HomeLayoutSettings.self, from: Data("{\"showCpu\":true}".utf8))
        XCTAssertTrue(legacyLayout.showNetworkTraffic)
    }

    func testDeviceTrafficRecordDailyAndMonthlyRolloverAndPersistence() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        let dec31Morning = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 0))!
        let dec31Evening = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 20, minute: 0))!
        let dec12 = cal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 10, minute: 0))!
        let jan01 = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 5))!

        var record = DeviceTrafficRecord(at: dec12, calendar: cal)
        XCTAssertEqual(record.dayKey, "2026-12-12")
        XCTAssertEqual(record.monthKey, "2026-12")

        // Accumulate on Dec 12
        record.recordDelta(
            wifi: NetworkTrafficCounters(rxBytes: 1000, txBytes: 200),
            cellular: NetworkTrafficCounters(rxBytes: 500, txBytes: 100),
            other: .zero,
            at: dec12,
            calendar: cal
        )
        XCTAssertEqual(record.daily.total.totalBytes, 1800)
        XCTAssertEqual(record.monthly.total.totalBytes, 1800)

        // Cross into Dec 31 (same month): daily resets, monthly keeps Dec 12 + adds Dec 31
        record.recordDelta(
            wifi: NetworkTrafficCounters(rxBytes: 300, txBytes: 100),
            cellular: .zero,
            other: .zero,
            at: dec31Morning,
            calendar: cal
        )
        XCTAssertEqual(record.dayKey, "2026-12-31")
        XCTAssertEqual(record.monthKey, "2026-12")
        XCTAssertEqual(record.daily.total.totalBytes, 400)
        XCTAssertEqual(record.monthly.total.totalBytes, 2200)

        // Same day later: both accumulate
        record.recordDelta(
            wifi: .zero,
            cellular: NetworkTrafficCounters(rxBytes: 600, txBytes: 200),
            other: .zero,
            at: dec31Evening,
            calendar: cal
        )
        XCTAssertEqual(record.daily.total.totalBytes, 1200)
        XCTAssertEqual(record.monthly.total.totalBytes, 3000)

        // Persist and reload via ConfigBridge
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-traffic-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bridge = ConfigBridge(configDir: tmp)
        bridge.saveTrafficRecords(["R5CX1234567": record])
        var reloaded = bridge.loadTrafficRecords()["R5CX1234567"]
        XCTAssertEqual(reloaded, record)

        // Cross into Jan 1st (new month): both daily and monthly reset!
        let rolled = reloaded?.rolloverIfNeeded(at: jan01, calendar: cal)
        XCTAssertEqual(rolled, true)
        XCTAssertEqual(reloaded?.dayKey, "2027-01-01")
        XCTAssertEqual(reloaded?.monthKey, "2027-01")
        XCTAssertEqual(reloaded?.daily, .zero)
        XCTAssertEqual(reloaded?.monthly, .zero)
    }

    func testMenuBarIconStateResolution() {
        let activeProxy = UsbProxyStatus.active(
            localPort: 10808,
            usePhoneVpn: true,
            systemProxyApplied: true,
            configuredServices: ["Wi-Fi"]
        )

        let disconnected = MenuBarIconState.resolve(isConnected: false, usbTetheringStatus: .inactive)
        XCTAssertEqual(disconnected, .disconnected)
        XCTAssertEqual(disconnected.symbolName, "iphone")
        XCTAssertNil(disconnected.networkBadgeSymbolName)

        let connectedIdle = MenuBarIconState.resolve(isConnected: true, usbTetheringStatus: .inactive)
        XCTAssertEqual(connectedIdle, .connected)
        XCTAssertEqual(connectedIdle.symbolName, "iphone")
        XCTAssertNil(connectedIdle.networkBadgeSymbolName)

        let connectedStarting = MenuBarIconState.resolve(isConnected: true, usbTetheringStatus: .starting)
        XCTAssertEqual(connectedStarting, .connected)
        XCTAssertEqual(connectedStarting.symbolName, "iphone")
        XCTAssertNil(connectedStarting.networkBadgeSymbolName)

        let sharingUnknown = MenuBarIconState.resolve(isConnected: true, usbTetheringStatus: activeProxy)
        XCTAssertEqual(sharingUnknown, .sharingNetwork(.unknown))
        XCTAssertEqual(sharingUnknown.symbolName, "iphone.radiowaves.left.and.right")
        XCTAssertNil(sharingUnknown.networkBadgeSymbolName)

        let sharingWifi = MenuBarIconState.resolve(
            isConnected: true,
            usbTetheringStatus: activeProxy,
            phoneNetworkType: .wifi
        )
        XCTAssertEqual(sharingWifi, .sharingNetwork(.wifi))
        XCTAssertEqual(sharingWifi.symbolName, "iphone")
        XCTAssertEqual(sharingWifi.networkBadgeSymbolName, "wifi")

        let sharingCellular = MenuBarIconState.resolve(
            isConnected: true,
            usbTetheringStatus: activeProxy,
            phoneNetworkType: .cellular
        )
        XCTAssertEqual(sharingCellular, .sharingNetwork(.cellular))
        XCTAssertEqual(sharingCellular.symbolName, "iphone")
        XCTAssertEqual(sharingCellular.networkBadgeSymbolName, "cellularbars")

        let sharingEthernet = MenuBarIconState.resolve(
            isConnected: true,
            usbTetheringStatus: activeProxy,
            phoneNetworkType: .ethernet
        )
        XCTAssertEqual(sharingEthernet, .sharingNetwork(.ethernet))
        XCTAssertEqual(sharingEthernet.symbolName, "iphone")
        XCTAssertEqual(sharingEthernet.networkBadgeSymbolName, "cable.connector")

        // Defensive check: disconnected always resolves to .disconnected even if proxy state lags
        let disconnectedWithActive = MenuBarIconState.resolve(
            isConnected: false,
            usbTetheringStatus: activeProxy,
            phoneNetworkType: .wifi
        )
        XCTAssertEqual(disconnectedWithActive, .disconnected)
        XCTAssertEqual(disconnectedWithActive.symbolName, "iphone")
        XCTAssertNil(disconnectedWithActive.networkBadgeSymbolName)
    }

    func testParseNetworkTypeLine() {
        XCTAssertEqual(UsbTetheringService.parseNetworkTypeLine("DEXBAR_NET:wifi"), .wifi)
        XCTAssertEqual(UsbTetheringService.parseNetworkTypeLine("DEXBAR_NET:CELLULAR\r"), .cellular)
        XCTAssertEqual(UsbTetheringService.parseNetworkTypeLine("  DEXBAR_NET:ethernet  "), .ethernet)
        XCTAssertEqual(UsbTetheringService.parseNetworkTypeLine("DEXBAR_NET:unknown"), .unknown)
        XCTAssertEqual(UsbTetheringService.parseNetworkTypeLine("DEXBAR_NET:satellite"), .unknown)
        XCTAssertNil(UsbTetheringService.parseNetworkTypeLine("DEXBAR_PROXY_READY"))
    }

    func testSmsNotificationLogcatAndDefaultPackageParsing() {
        let samsungLine = "12-14 10:53:40.171 29055 29055 I notification_enqueue: [10123,18532,com.samsung.android.messaging,123,com.samsung.android.messaging:MESSAGE_RECEIVED:979,0,Notification(channel=CHANNEL_ID_SMS_MMS),0,1,NULL]"
        XCTAssertEqual(
            SmsNotificationParser.parseNotificationEnqueuePackage(line: samsungLine),
            "com.samsung.android.messaging"
        )

        let systemUiLine = "12-14 10:51:57.129 29055 29055 I notification_enqueue: [10044,30058,com.android.systemui,2114586824,tag_battery_protection,-1,Notification(channel=CHR),1,1,NULL]"
        XCTAssertEqual(
            SmsNotificationParser.parseNotificationEnqueuePackage(line: systemUiLine),
            "com.android.systemui"
        )
        XCTAssertNil(SmsNotificationParser.parseNotificationEnqueuePackage(line: "12-14 10:53:40.179 29055 29055 I notification_cancel: [10123,18532,com.samsung.android.messaging]"))

        XCTAssertTrue(SmsNotificationParser.isSmsPackage("com.samsung.android.messaging", defaultSmsPackage: nil))
        XCTAssertTrue(SmsNotificationParser.isSmsPackage("com.custom.sms", defaultSmsPackage: "com.custom.sms"))
        XCTAssertFalse(SmsNotificationParser.isSmsPackage("com.android.systemui", defaultSmsPackage: "com.samsung.android.messaging"))

        XCTAssertEqual(
            SmsNotificationParser.parseDefaultSmsPackage(roleOutput: "com.samsung.android.messaging\n", secureSettingOutput: "null\n"),
            "com.samsung.android.messaging"
        )
        XCTAssertEqual(
            SmsNotificationParser.parseDefaultSmsPackage(roleOutput: "\n", secureSettingOutput: "com.google.android.apps.messaging\n"),
            "com.google.android.apps.messaging"
        )
        XCTAssertNil(SmsNotificationParser.parseDefaultSmsPackage(roleOutput: "null", secureSettingOutput: "null"))
        XCTAssertEqual(SmsNotificationParser.parseLatestSmsId("Row: 0 _id=4380\n"), 4380)
        XCTAssertNil(SmsNotificationParser.parseLatestSmsId("No result found.\n"))
    }

    func testSmsContentQueryParsingAndSettingsPersistence() throws {
        XCTAssertEqual(
            SmsNotificationParser.parseContentQueryOutput("No result found.\n", smsPackageName: "com.samsung.android.messaging"),
            []
        )

        let rawOutput = """
        Row: 0 _id=4380, address=106550107299727, date=1797216819529, body=【网商银行】验证码 123456, 利率=4.8%
        第二行内容，包含逗号, 和等号=测试
        Row: 1 _id=4381, address=10086, date=1797216900000, body=您的话费余额充足
        """
        let parsed = SmsNotificationParser.parseContentQueryOutput(rawOutput, smsPackageName: "com.samsung.android.messaging")
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].id, 4380)
        XCTAssertEqual(parsed[0].sender, "106550107299727")
        XCTAssertEqual(parsed[0].timestampMs, 1797216819529)
        XCTAssertEqual(parsed[0].body, "【网商银行】验证码 123456, 利率=4.8%\n第二行内容，包含逗号, 和等号=测试")
        XCTAssertEqual(parsed[0].notificationTitle, "短信 · 106550107299727")
        XCTAssertEqual(parsed[1].id, 4381)
        XCTAssertEqual(parsed[1].sender, "10086")
        XCTAssertEqual(parsed[1].body, "您的话费余额充足")

        // Legacy AppSettings JSON without smsNotificationEnabled should default to true
        let legacyDecoded = try JSONDecoder().decode(AppSettings.self, from: Data("{\"muteAudio\":false}".utf8))
        XCTAssertTrue(legacyDecoded.smsNotificationEnabled)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-sms-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bridge = ConfigBridge(configDir: tmp)
        var settings = AppSettings()
        settings.smsNotificationEnabled = false
        bridge.saveSettings(settings, pinnedPackages: [], customNames: [:])
        XCTAssertFalse(bridge.loadSettings().smsNotificationEnabled)
    }

    func testParseRecursiveStatOutput() {
        let output = """
        1700000100|1024|/sdcard/Notes/hello world.md
        1700000200|2048|/sdcard/Notes/sub/doc.txt
        1700000300|512|/sdcard/Notes/.DS_Store
        1700000400|256|/sdcard/Notes/sub/._appledouble
        invalid-line
        """
        let parsed = AdbFileService.parseRecursiveStatOutput(output, rootPath: "/sdcard/Notes/")
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0], SyncFileEntry(relativePath: "hello world.md", sizeBytes: 1024, modifiedEpoch: 1700000100))
        XCTAssertEqual(parsed[1], SyncFileEntry(relativePath: "sub/doc.txt", sizeBytes: 2048, modifiedEpoch: 1700000200))
    }

    func testFolderSyncPlanMacToPhone() {
        let macRoot = URL(fileURLWithPath: "/tmp/mac-sync")
        let phoneRoot = "/sdcard/Sync"
        let macFiles: [String: SyncFileEntry] = [
            "new-on-mac.md": SyncFileEntry(relativePath: "new-on-mac.md", sizeBytes: 100, modifiedEpoch: 2000),
            "updated-on-mac.md": SyncFileEntry(relativePath: "updated-on-mac.md", sizeBytes: 150, modifiedEpoch: 2050),
            "same-tolerance.md": SyncFileEntry(relativePath: "same-tolerance.md", sizeBytes: 300, modifiedEpoch: 2001)
        ]
        let phoneFiles: [String: SyncFileEntry] = [
            "updated-on-mac.md": SyncFileEntry(relativePath: "updated-on-mac.md", sizeBytes: 120, modifiedEpoch: 2000),
            "same-tolerance.md": SyncFileEntry(relativePath: "same-tolerance.md", sizeBytes: 300, modifiedEpoch: 2000),
            "phone-only.md": SyncFileEntry(relativePath: "phone-only.md", sizeBytes: 50, modifiedEpoch: 2000)
        ]

        let (actions, skipped) = FolderSyncService.buildPlan(
            macFiles: macFiles,
            phoneFiles: phoneFiles,
            baseline: FolderSyncBaseline(),
            direction: .macToPhone,
            macRoot: macRoot,
            phoneRoot: phoneRoot
        )

        XCTAssertEqual(skipped, 2) // same-tolerance.md + phone-only.md (safe no-delete)
        XCTAssertEqual(actions.count, 2)
        if case .upload(let rel, _, _, _, let overwrites, _) = actions[0] {
            XCTAssertEqual(rel, "new-on-mac.md")
            XCTAssertFalse(overwrites)
        } else {
            XCTFail("Expected upload for new-on-mac.md")
        }
        if case .upload(let rel, _, _, _, let overwrites, let existingEpoch) = actions[1] {
            XCTAssertEqual(rel, "updated-on-mac.md")
            XCTAssertTrue(overwrites)
            XCTAssertEqual(existingEpoch, 2000)
        } else {
            XCTFail("Expected overwrite upload for updated-on-mac.md")
        }
    }

    func testFolderSyncPlanPhoneToMac() {
        let macRoot = URL(fileURLWithPath: "/tmp/mac-sync")
        let phoneRoot = "/sdcard/Sync"
        let macFiles: [String: SyncFileEntry] = [
            "mac-only.md": SyncFileEntry(relativePath: "mac-only.md", sizeBytes: 100, modifiedEpoch: 2000),
            "updated-on-phone.md": SyncFileEntry(relativePath: "updated-on-phone.md", sizeBytes: 120, modifiedEpoch: 2000)
        ]
        let phoneFiles: [String: SyncFileEntry] = [
            "new-on-phone.md": SyncFileEntry(relativePath: "new-on-phone.md", sizeBytes: 80, modifiedEpoch: 2010),
            "updated-on-phone.md": SyncFileEntry(relativePath: "updated-on-phone.md", sizeBytes: 140, modifiedEpoch: 2060)
        ]

        let (actions, skipped) = FolderSyncService.buildPlan(
            macFiles: macFiles,
            phoneFiles: phoneFiles,
            baseline: FolderSyncBaseline(),
            direction: .phoneToMac,
            macRoot: macRoot,
            phoneRoot: phoneRoot
        )

        XCTAssertEqual(skipped, 1) // mac-only.md preserved
        XCTAssertEqual(actions.count, 2)
        if case .download(let rel, _, _, _, _, let overwrites, _) = actions[0] {
            XCTAssertEqual(rel, "new-on-phone.md")
            XCTAssertFalse(overwrites)
        } else {
            XCTFail("Expected download for new-on-phone.md")
        }
        if case .download(let rel, _, _, _, _, let overwrites, let existingMacEpoch) = actions[1] {
            XCTAssertEqual(rel, "updated-on-phone.md")
            XCTAssertTrue(overwrites)
            XCTAssertEqual(existingMacEpoch, 2000)
        } else {
            XCTFail("Expected overwrite download for updated-on-phone.md")
        }
    }

    func testFolderSyncPlanBidirectionalWithBaselinePreventsLoop() {
        let macRoot = URL(fileURLWithPath: "/tmp/mac-sync")
        let phoneRoot = "/sdcard/Sync"
        // Simulate Android FUSE shifted mtime after previous push: mac=1000, phone=1500, but recorded in baseline!
        let baseline = FolderSyncBaseline(entries: [
            "pushed-earlier.md": SyncBaselineEntry(sizeBytes: 500, macModifiedEpoch: 1000, phoneModifiedEpoch: 1500)
        ])
        let macFiles: [String: SyncFileEntry] = [
            "pushed-earlier.md": SyncFileEntry(relativePath: "pushed-earlier.md", sizeBytes: 500, modifiedEpoch: 1000),
            "mac-add.md": SyncFileEntry(relativePath: "mac-add.md", sizeBytes: 10, modifiedEpoch: 2000)
        ]
        let phoneFiles: [String: SyncFileEntry] = [
            "pushed-earlier.md": SyncFileEntry(relativePath: "pushed-earlier.md", sizeBytes: 500, modifiedEpoch: 1500),
            "phone-add.md": SyncFileEntry(relativePath: "phone-add.md", sizeBytes: 20, modifiedEpoch: 2000)
        ]

        let (actions, skipped) = FolderSyncService.buildPlan(
            macFiles: macFiles,
            phoneFiles: phoneFiles,
            baseline: baseline,
            direction: .bidirectionalNewest,
            macRoot: macRoot,
            phoneRoot: phoneRoot
        )

        XCTAssertEqual(skipped, 1) // pushed-earlier.md skipped thanks to baseline
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions.map(\.relativePath), ["mac-add.md", "phone-add.md"])
    }

    func testFolderSyncConfigPersistence() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-sync-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bridge = ConfigBridge(configDir: tmp)

        let pair = FolderSyncPair(
            name: "Obsidian 笔记",
            macPath: "/Users/test/Notes",
            phonePath: "/sdcard/Notes",
            autoSyncEnabled: true,
            autoSyncRule: .bidirectionalNewest
        )
        bridge.saveFolderSyncPairs([pair])
        XCTAssertEqual(bridge.loadFolderSyncPairs(), [pair])

        let baseline = FolderSyncBaseline(entries: [
            "a.md": SyncBaselineEntry(sizeBytes: 42, macModifiedEpoch: 1000, phoneModifiedEpoch: 1005)
        ])
        bridge.saveFolderSyncBaselines([pair.id: baseline])
        XCTAssertEqual(bridge.loadFolderSyncBaselines()[pair.id], baseline)

        let rollbackRecord = FolderSyncRollbackRecord(
            mac: SyncRollbackSnapshot(
                target: .mac,
                createdAt: Date(timeIntervalSince1970: 1700000000),
                overwrittenFiles: [SyncRollbackFileRecord(relativePath: "a.md", backupRelativePath: "a.md", originalModifiedEpoch: 1000)],
                addedRelativePaths: ["b.md"]
            ),
            phone: nil
        )
        bridge.saveFolderSyncRollbacks([pair.id: rollbackRecord])
        XCTAssertEqual(bridge.loadFolderSyncRollbacks()[pair.id], rollbackRecord)
    }

    func testMacRollbackRestoresOverwrittenAndDeletesAddedFiles() throws {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("dexbar-rollback-\(UUID().uuidString)")
        let macDir = tmpRoot.appendingPathComponent("mac", isDirectory: true)
        let backupRoot = tmpRoot.appendingPathComponent("backups", isDirectory: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        try fm.createDirectory(at: macDir, withIntermediateDirectories: true)

        let pair = FolderSyncPair(name: "Test", macPath: macDir.path, phonePath: "/sdcard/Test")
        let backupDir = FolderSyncService.targetBackupDirectory(pairID: pair.id, target: .mac, backupRootURL: backupRoot)
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

        // Current state after a Phone -> Mac sync:
        // - note.md was overwritten with "new content" (original "old content" saved in backup)
        // - added.md was newly created
        // - untouched.md was untouched
        let noteURL = macDir.appendingPathComponent("note.md")
        let addedURL = macDir.appendingPathComponent("added.md")
        let untouchedURL = macDir.appendingPathComponent("untouched.md")
        try "new content".write(to: noteURL, atomically: true, encoding: .utf8)
        try "added content".write(to: addedURL, atomically: true, encoding: .utf8)
        try "keep me".write(to: untouchedURL, atomically: true, encoding: .utf8)

        let backupNoteURL = backupDir.appendingPathComponent("note.md")
        try "old content".write(to: backupNoteURL, atomically: true, encoding: .utf8)

        let snapshot = SyncRollbackSnapshot(
            target: .mac,
            overwrittenFiles: [SyncRollbackFileRecord(relativePath: "note.md", backupRelativePath: "note.md", originalModifiedEpoch: 1700000000)],
            addedRelativePaths: ["added.md"]
        )
        let baseline = FolderSyncBaseline(entries: [
            "note.md": SyncBaselineEntry(sizeBytes: 11, macModifiedEpoch: 1700001000, phoneModifiedEpoch: 1700001000),
            "added.md": SyncBaselineEntry(sizeBytes: 13, macModifiedEpoch: 1700001000, phoneModifiedEpoch: 1700001000),
            "untouched.md": SyncBaselineEntry(sizeBytes: 7, macModifiedEpoch: 1700000000, phoneModifiedEpoch: 1700000000)
        ])

        let service = FolderSyncService(fileService: AdbFileService(tools: DexToolPaths.detect()))
        let updatedBaseline = try service.rollbackMac(
            pair: pair,
            snapshot: snapshot,
            backupRootURL: backupRoot,
            baseline: baseline
        ) { _ in }

        XCTAssertEqual(try String(contentsOf: noteURL, encoding: .utf8), "old content")
        XCTAssertFalse(fm.fileExists(atPath: addedURL.path))
        XCTAssertEqual(try String(contentsOf: untouchedURL, encoding: .utf8), "keep me")
        XCTAssertFalse(fm.fileExists(atPath: backupDir.path))
        XCTAssertNil(updatedBaseline.entries["note.md"])
        XCTAssertNil(updatedBaseline.entries["added.md"])
        XCTAssertNotNil(updatedBaseline.entries["untouched.md"])
    }

    func testParsePreferredDeviceConnectionExtractsTransportID() {
        let output = """
        List of devices attached
        192.168.1.8:41000      device product:e2q model:SM_S9260 transport_id:12
        R5CX22TBNYT            device usb:17825792X product:e2qzcx model:SM_S9260 device:e2q transport_id:67
        """
        let conn = AdbService.parsePreferredDeviceConnection(output)
        XCTAssertEqual(
            conn,
            AdbDeviceConnection(serial: "R5CX22TBNYT", transport: .usb, transportID: "67")
        )

        let replugged = """
        List of devices attached
        R5CX22TBNYT            device usb:17825792X product:e2qzcx model:SM_S9260 device:e2q transport_id:68
        """
        let conn2 = AdbService.parsePreferredDeviceConnection(replugged)
        XCTAssertEqual(conn2?.serial, "R5CX22TBNYT")
        XCTAssertEqual(conn2?.transport, .usb)
        XCTAssertEqual(conn2?.transportID, "68")
        XCTAssertNotEqual(conn?.transportID, conn2?.transportID)
    }

    func testParseForwardListHasMapping() {
        let forwardList = """
        R5CX22TBNYT tcp:53444 localabstract:scrcpy_0ddf3e72
        R5CX22TBNYT tcp:10808 localabstract:dexbar-proxy
        OTHERDEV tcp:10809 localabstract:dexbar-proxy
        """
        XCTAssertTrue(UsbTetheringService.parseForwardListHasMapping(
            forwardList, serial: "R5CX22TBNYT", localPort: 10808
        ))
        XCTAssertFalse(UsbTetheringService.parseForwardListHasMapping(
            forwardList, serial: "R5CX22TBNYT", localPort: 10809
        ))
        XCTAssertFalse(UsbTetheringService.parseForwardListHasMapping(
            forwardList, serial: "OTHERDEV", localPort: 10808
        ))
        XCTAssertFalse(UsbTetheringService.parseForwardListHasMapping(
            "", serial: "R5CX22TBNYT", localPort: 10808
        ))
    }

    func testSanitizedProxySnapshotStripsManagedEndpoint() {
        let dirty = MacServiceProxySnapshot(
            serviceName: "Wi-Fi",
            web: MacProxyEndpoint(enabled: true, server: "127.0.0.1", port: 10808),
            secureWeb: MacProxyEndpoint(enabled: true, server: "127.0.0.1", port: 7897),
            socks: MacProxyEndpoint(enabled: true, server: "127.0.0.1", port: 10808)
        )
        let cleaned = MacSystemProxyService.sanitizedSnapshot(dirty, managedHost: "127.0.0.1", managedPort: 10808)
        XCTAssertEqual(cleaned.web, MacProxyEndpoint(enabled: false, server: "", port: 0))
        XCTAssertEqual(cleaned.secureWeb, MacProxyEndpoint(enabled: true, server: "127.0.0.1", port: 7897))
        XCTAssertEqual(cleaned.socks, MacProxyEndpoint(enabled: false, server: "", port: 0))
    }

    func testProbeSocks5TunnelAgainstLocalMockServer() throws {
        func startMockServer(reply: [UInt8]?) throws -> (fd: Int32, port: Int, queue: DispatchQueue) {
            let serverFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            XCTAssertGreaterThanOrEqual(serverFD, 0)
            var reuse: Int32 = 1
            _ = setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0 // ephemeral port
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let bindRes = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(serverFD, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            XCTAssertEqual(bindRes, 0)
            XCTAssertEqual(Darwin.listen(serverFD, 4), 0)

            var boundAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.getsockname(serverFD, sockPtr, &addrLen)
                }
            }
            let port = Int(UInt16(bigEndian: boundAddr.sin_port))
            let q = DispatchQueue(label: "test.mock.socks5.\(port)")
            q.async {
                let clientFD = Darwin.accept(serverFD, nil, nil)
                guard clientFD >= 0 else { return }
                defer { Darwin.close(clientFD) }
                if let reply {
                    var req = [UInt8](repeating: 0, count: 3)
                    _ = Darwin.recv(clientFD, &req, req.count, 0)
                    _ = reply.withUnsafeBytes { buf in
                        Darwin.send(clientFD, buf.baseAddress, buf.count, 0)
                    }
                }
                // When reply == nil, immediately close to simulate dead phone-side dexbar-proxy behind adb forward
            }
            return (serverFD, port, q)
        }

        // Case 1: Healthy SOCKS5 endpoint replies [0x05, 0x00]
        let healthyServer = try startMockServer(reply: [0x05, 0x00])
        defer { Darwin.close(healthyServer.fd) }
        XCTAssertTrue(UsbTetheringService.probeSocks5Tunnel(port: healthyServer.port, timeoutMs: 1000))

        // Case 2: Port accepts TCP connect() but immediately closes (simulates dead phone proxy behind adb forward)
        let deadServer = try startMockServer(reply: nil)
        defer { Darwin.close(deadServer.fd) }
        XCTAssertFalse(UsbTetheringService.probeSocks5Tunnel(port: deadServer.port, timeoutMs: 1000))
    }

    func testHomeLayoutHeaderIconTogglesDefaultsLegacyAndPersistence() throws {
        let defaultLayout = HomeLayoutSettings()
        XCTAssertTrue(defaultLayout.showUsbTetheringButton)
        XCTAssertTrue(defaultLayout.showFileTransferButton)
        XCTAssertTrue(defaultLayout.showMirrorButton)
        XCTAssertTrue(defaultLayout.showDexButton)

        // Legacy JSON missing new top-right icon fields should default to true
        let legacyDecoded = try JSONDecoder().decode(HomeLayoutSettings.self, from: Data("{\"showPerformanceStrip\":false}".utf8))
        XCTAssertFalse(legacyDecoded.showPerformanceStrip)
        XCTAssertTrue(legacyDecoded.showUsbTetheringButton)
        XCTAssertTrue(legacyDecoded.showFileTransferButton)
        XCTAssertTrue(legacyDecoded.showMirrorButton)
        XCTAssertTrue(legacyDecoded.showDexButton)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-header-icons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bridge = ConfigBridge(configDir: tmp)
        var settings = AppSettings()
        settings.homeLayout.showUsbTetheringButton = false
        settings.homeLayout.showFileTransferButton = false
        settings.homeLayout.showMirrorButton = true
        settings.homeLayout.showDexButton = false
        bridge.saveSettings(settings, pinnedPackages: [], customNames: [:])

        let reloaded = bridge.loadSettings().homeLayout
        XCTAssertFalse(reloaded.showUsbTetheringButton)
        XCTAssertFalse(reloaded.showFileTransferButton)
        XCTAssertTrue(reloaded.showMirrorButton)
        XCTAssertFalse(reloaded.showDexButton)
    }

    func testScreenshotTransferServiceParsersAndArguments() {
        // 1. content call scan_file URI parsing
        let scanOut = "Result: Bundle[{uri=content://media/external/images/media/45678}]"
        XCTAssertEqual(
            ScreenshotTransferService.parseMediaContentURI(from: scanOut),
            "content://media/external/images/media/45678"
        )

        // 2. content query _id fallback parsing
        let queryOut = "Row: 0 _id=98765"
        XCTAssertEqual(
            ScreenshotTransferService.parseMediaContentURI(from: queryOut),
            "content://media/external/images/media/98765"
        )
        XCTAssertNil(ScreenshotTransferService.parseMediaContentURI(from: "No result found."))

        // 3. ACTION_SEND arguments with and without displayID
        let argsWithDisplay = ScreenshotTransferService.buildSendImageIntentArguments(
            serial: "R5CX1234",
            contentURI: "content://media/external/images/media/45678",
            packageName: "com.tencent.mm",
            displayID: 12
        )
        XCTAssertEqual(argsWithDisplay.prefix(3), ["-s", "R5CX1234", "shell"])
        let shellCmd = argsWithDisplay[3]
        XCTAssertTrue(shellCmd.contains("-a android.intent.action.SEND"))
        XCTAssertTrue(shellCmd.contains("-t image/png"))
        XCTAssertTrue(shellCmd.contains("--grant-read-uri-permission"))
        XCTAssertTrue(shellCmd.contains("-p 'com.tencent.mm'"))
        XCTAssertTrue(shellCmd.contains("--display 12"))

        let argsNoDisplay = ScreenshotTransferService.buildSendImageIntentArguments(
            serial: "R5CX1234",
            contentURI: "content://media/external/images/media/45678",
            packageName: "com.tencent.mm",
            displayID: nil
        )
        XCTAssertFalse(argsNoDisplay[3].contains("--display"))

        // 4. Capture mode arguments (selection / window / fullScreen)
        XCTAssertEqual(
            ScreenshotTransferService.buildCaptureArguments(mode: .selection, outputPath: "/tmp/a.png"),
            ["-i", "-x", "/tmp/a.png"]
        )
        XCTAssertEqual(
            ScreenshotTransferService.buildCaptureArguments(mode: .window, outputPath: "/tmp/a.png"),
            ["-i", "-w", "-x", "/tmp/a.png"]
        )
        XCTAssertEqual(
            ScreenshotTransferService.buildCaptureArguments(mode: .fullScreen, outputPath: "/tmp/a.png"),
            ["-x", "/tmp/a.png"]
        )

        // 5. Intent failure detection
        XCTAssertTrue(ScreenshotTransferService.outputIndicatesIntentFailure("Error: Activity not started, unable to resolve Intent"))
        XCTAssertFalse(ScreenshotTransferService.outputIndicatesIntentFailure("Starting: Intent { act=android.intent.action.SEND }"))
    }

    func testPrimaryWindowBoundsSelection() {
        let smallRect = CGRect(x: 10, y: 10, width: 20, height: 20).dictionaryRepresentation
        let mainRect = CGRect(x: 100, y: 80, width: 420, height: 860).dictionaryRepresentation
        let otherRect = CGRect(x: 0, y: 0, width: 1200, height: 900).dictionaryRepresentation

        let windows: [[String: Any]] = [
            [kCGWindowOwnerPID as String: Int32(500), kCGWindowLayer as String: 0, kCGWindowBounds as String: smallRect],
            [kCGWindowOwnerPID as String: Int32(500), kCGWindowLayer as String: 25, kCGWindowBounds as String: otherRect],
            [kCGWindowOwnerPID as String: Int32(500), kCGWindowLayer as String: 0, kCGWindowBounds as String: mainRect],
            [kCGWindowOwnerPID as String: Int32(600), kCGWindowLayer as String: 0, kCGWindowBounds as String: otherRect]
        ]
        XCTAssertEqual(
            ScrcpyLauncher.primaryWindowBounds(forPID: 500, inWindowList: windows),
            CGRect(x: 100, y: 80, width: 420, height: 860)
        )
        XCTAssertNil(ScrcpyLauncher.primaryWindowBounds(forPID: 999, inWindowList: windows))
    }

    func testScreenshotSettingsDefaultsLegacyDecodeAndPersistence() throws {
        XCTAssertEqual(ScreenshotTransferService.remoteScreenshotDir, "/storage/emulated/0/Download/dexbar/screenshots")

        let defaults = AppSettings()
        XCTAssertTrue(defaults.homeLayout.showScreenshotButton)

        // Legacy JSON missing showScreenshotButton should default to true
        let legacyDecoded = try JSONDecoder().decode(AppSettings.self, from: Data("{\"muteAudio\":true}".utf8))
        XCTAssertTrue(legacyDecoded.homeLayout.showScreenshotButton)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dexbar-shot-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bridge = ConfigBridge(configDir: tmp)
        var settings = AppSettings()
        settings.homeLayout.showScreenshotButton = false
        bridge.saveSettings(settings, pinnedPackages: [], customNames: [:])

        let reloaded = bridge.loadSettings()
        XCTAssertFalse(reloaded.homeLayout.showScreenshotButton)
    }
}
