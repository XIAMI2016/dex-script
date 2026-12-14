import Foundation

public enum MacSystemProxyService {
    private static let networksetupPath = "/usr/sbin/networksetup"
    private static let excludedServiceKeywords = [
        "thunderbolt",
        "iphone usb",
        "samsung_android",
        "bluetooth"
    ]

    public static func parseActiveNetworkServices(_ output: String) -> [String] {
        var result: [String] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("An asterisk") { continue }
            if line.hasPrefix("*") { continue } // Disabled service
            let lower = line.lowercased()
            if excludedServiceKeywords.contains(where: { lower.contains($0) }) {
                continue
            }
            if !result.contains(line) {
                result.append(line)
            }
        }
        return result
    }

    public static func parseProxyEndpoint(_ output: String) -> MacProxyEndpoint {
        var enabled = false
        var server = ""
        var port = 0
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Enabled:") {
                let val = line.dropFirst("Enabled:".count).trimmingCharacters(in: .whitespaces).lowercased()
                enabled = (val == "yes" || val == "1" || val == "true")
            } else if line.hasPrefix("Server:") {
                server = line.dropFirst("Server:".count).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Port:") {
                let val = line.dropFirst("Port:".count).trimmingCharacters(in: .whitespaces)
                port = Int(val) ?? 0
            }
        }
        return MacProxyEndpoint(enabled: enabled, server: server, port: port)
    }

    public static func listEligibleServices() async -> [String] {
        let res = await ShellRunner.run(
            executable: networksetupPath,
            arguments: ["-listallnetworkservices"],
            timeout: 4
        )
        guard res.exitCode == 0 else { return [] }
        return parseActiveNetworkServices(res.stdout)
    }

    public static func captureSnapshot(for service: String) async -> MacServiceProxySnapshot {
        async let webRes = ShellRunner.run(executable: networksetupPath, arguments: ["-getwebproxy", service], timeout: 3)
        async let secureRes = ShellRunner.run(executable: networksetupPath, arguments: ["-getsecurewebproxy", service], timeout: 3)
        async let socksRes = ShellRunner.run(executable: networksetupPath, arguments: ["-getsocksfirewallproxy", service], timeout: 3)

        let web = parseProxyEndpoint(await webRes.stdout)
        let secure = parseProxyEndpoint(await secureRes.stdout)
        let socks = parseProxyEndpoint(await socksRes.stdout)
        return MacServiceProxySnapshot(serviceName: service, web: web, secureWeb: secure, socks: socks)
    }

    /// Strips any leftover endpoint pointing to DexBar's own managed proxy (`host:port`) from a
    /// captured snapshot so `restoreSystemProxy` never re-enables a stale DexBar proxy on teardown.
    public static func sanitizedSnapshot(
        _ snapshot: MacServiceProxySnapshot,
        managedHost: String,
        managedPort: Int
    ) -> MacServiceProxySnapshot {
        func clean(_ endpoint: MacProxyEndpoint) -> MacProxyEndpoint {
            let normalizedHost = endpoint.server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let targetHost = managedHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if endpoint.enabled && normalizedHost == targetHost && endpoint.port == managedPort {
                return MacProxyEndpoint(enabled: false, server: "", port: 0)
            }
            return endpoint
        }
        return MacServiceProxySnapshot(
            serviceName: snapshot.serviceName,
            web: clean(snapshot.web),
            secureWeb: clean(snapshot.secureWeb),
            socks: clean(snapshot.socks)
        )
    }

    public static func applySystemProxy(
        host: String = "127.0.0.1",
        port: Int
    ) async -> (appliedServices: [String], snapshots: [MacServiceProxySnapshot]) {
        let services = await listEligibleServices()
        guard !services.isEmpty else { return ([], []) }

        var snapshots: [MacServiceProxySnapshot] = []
        var applied: [String] = []
        let portStr = String(port)

        for service in services {
            let rawSnap = await captureSnapshot(for: service)
            let snap = sanitizedSnapshot(rawSnap, managedHost: host, managedPort: port)
            let webSet = await ShellRunner.run(
                executable: networksetupPath,
                arguments: ["-setwebproxy", service, host, portStr],
                timeout: 4
            )
            let secureSet = await ShellRunner.run(
                executable: networksetupPath,
                arguments: ["-setsecurewebproxy", service, host, portStr],
                timeout: 4
            )
            let socksSet = await ShellRunner.run(
                executable: networksetupPath,
                arguments: ["-setsocksfirewallproxy", service, host, portStr],
                timeout: 4
            )

            if webSet.exitCode == 0 || secureSet.exitCode == 0 || socksSet.exitCode == 0 {
                _ = await ShellRunner.run(executable: networksetupPath, arguments: ["-setwebproxystate", service, "on"], timeout: 3)
                _ = await ShellRunner.run(executable: networksetupPath, arguments: ["-setsecurewebproxystate", service, "on"], timeout: 3)
                _ = await ShellRunner.run(executable: networksetupPath, arguments: ["-setsocksfirewallproxystate", service, "on"], timeout: 3)
                snapshots.append(snap)
                applied.append(service)
            }
        }
        return (applied, snapshots)
    }

    public static func restoreSystemProxy(snapshots: [MacServiceProxySnapshot]) async {
        for snap in snapshots {
            await restoreEndpoint(
                snap.web,
                service: snap.serviceName,
                setFlag: "-setwebproxy",
                stateFlag: "-setwebproxystate"
            )
            await restoreEndpoint(
                snap.secureWeb,
                service: snap.serviceName,
                setFlag: "-setsecurewebproxy",
                stateFlag: "-setsecurewebproxystate"
            )
            await restoreEndpoint(
                snap.socks,
                service: snap.serviceName,
                setFlag: "-setsocksfirewallproxy",
                stateFlag: "-setsocksfirewallproxystate"
            )
        }
    }

    private static func restoreEndpoint(
        _ endpoint: MacProxyEndpoint,
        service: String,
        setFlag: String,
        stateFlag: String
    ) async {
        if endpoint.enabled && !endpoint.server.isEmpty && endpoint.port > 0 {
            _ = await ShellRunner.run(
                executable: networksetupPath,
                arguments: [setFlag, service, endpoint.server, String(endpoint.port)],
                timeout: 4
            )
            _ = await ShellRunner.run(
                executable: networksetupPath,
                arguments: [stateFlag, service, "on"],
                timeout: 3
            )
        } else {
            _ = await ShellRunner.run(
                executable: networksetupPath,
                arguments: [stateFlag, service, "off"],
                timeout: 3
            )
        }
    }
}
