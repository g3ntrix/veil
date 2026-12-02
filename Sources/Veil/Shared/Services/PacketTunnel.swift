import Foundation

@MainActor
final class PacketTunnel {
    private var lease: URL?
    private let helperPath = "/Library/PrivilegedHelperTools/com.g3ntrix.veil-tun"
    private let bridgePath = "/Library/PrivilegedHelperTools/com.g3ntrix.veil-tun2socks"

    static func uplink() async -> String? {
        let result = await ProcessRunner.run("/sbin/route", ["-n", "get", "default"], timeout: 5)
        for line in result.stdout.components(separatedBy: .newlines) {
            let fields = line.split { $0.isWhitespace }
            if fields.count == 2, fields[0] == "interface:" { return String(fields[1]) }
        }
        return nil
    }

    func start(port: Int, serverIPs: [String], bypassIPs: [String]) async throws {
        guard let server = serverIPs.first else { throw failure("System-wide tunnel requires an IPv4 address for the Veil server.") }
        guard let helper = Bundle.main.url(forResource: "veil-tun", withExtension: nil),
              let bridge = Bundle.main.url(forResource: "tun2socks", withExtension: nil) else {
            throw failure("The system-wide tunnel helper is missing from this build.")
        }

        try await installHelperIfNeeded(helper: helper, bridge: bridge)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("veil-tun-\(getpid())-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        lease = directory
        let arguments = ["-n", helperPath, "start", String(port), directory.path, String(getpid()), server] + bypassIPs.filter { $0 != server }
        let result = await ProcessRunner.run("/usr/bin/sudo", arguments, timeout: 15)
        guard result.status == 0, lease == directory else {
            if lease == directory { stop() }
            throw failure(result.stderr.isEmpty ? "Could not start the system-wide tunnel." : result.stderr)
        }
    }

    private func installHelperIfNeeded(helper: URL, bridge: URL) async throws {
        let probe = await ProcessRunner.run("/usr/bin/sudo", ["-n", helperPath, "version"], timeout: 5)
        if probe.status == 0, probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "2" { return }

        let user = NSUserName()
        guard user.range(of: #"^[a-zA-Z_][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil else {
            throw failure("Could not authorize the tunnel helper for this macOS account.")
        }
        let rule = "\(user) ALL=(root) NOPASSWD: \(helperPath) version, \(helperPath) start *\n"
        let encodedRule = Data(rule.utf8).base64EncodedString()
        func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        let script = """
        set -eu
        PATH=/usr/bin:/bin:/usr/sbin:/sbin
        umask 077
        stage=$(mktemp -d /private/var/run/veil-install.XXXXXX)
        trap 'rm -rf "$stage"' EXIT
        install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools /etc/sudoers.d
        install -o root -g wheel -m 755 \(quote(helper.path)) "$stage/helper"
        install -o root -g wheel -m 755 \(quote(bridge.path)) "$stage/bridge"
        printf %s \(quote(encodedRule)) | base64 -D > "$stage/rule"
        chown root:wheel "$stage/rule"
        chmod 440 "$stage/rule"
        /usr/sbin/visudo -cf "$stage/rule" >/dev/null
        mv -f "$stage/bridge" \(quote(bridgePath))
        mv -f "$stage/helper" \(quote(helperPath))
        mv -f "$stage/rule" /etc/sudoers.d/veil-packet-tunnel
        """
        let command = "/bin/bash -c " + quote(script)
        let appleScript = """
        on run argv
            do shell script (item 1 of argv) with administrator privileges
        end run
        """
        let result = await ProcessRunner.run("/usr/bin/osascript", ["-e", appleScript, command], timeout: 120)
        guard result.status == 0 else {
            throw failure(result.stderr.isEmpty ? "Could not install the tunnel helper." : result.stderr)
        }
    }

    func stop() {
        if let lease { try? FileManager.default.removeItem(at: lease) }
        lease = nil
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "Veil.PacketTunnel", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
