import Foundation

enum XrayConfigBuilder {
    struct LAN: Equatable {
        var user: String
        var password: String
    }

    static func config(secrets: ProfileSecrets, settings: TunnelSettings, lan: LAN?) -> [String: Any] {
        let sniff: [String: Any] = ["enabled": true, "destOverride": ["http", "tls", "quic"]]
        var tunnelSniff = sniff
        if settings.directInterface != nil { tunnelSniff["routeOnly"] = true }
        var inbounds: [[String: Any]] = [
            ["tag": "socks", "port": settings.socksPort, "listen": "127.0.0.1", "protocol": "socks",
             "settings": ["udp": true], "sniffing": tunnelSniff],
            ["tag": "socks2", "port": settings.socks2Port, "listen": "127.0.0.1", "protocol": "socks",
             "settings": ["udp": true], "sniffing": sniff],
            ["tag": "http", "port": settings.httpPort, "listen": "127.0.0.1", "protocol": "http", "sniffing": sniff],
        ]
        if let lan {
            inbounds.append([
                "tag": "lan", "port": settings.lanPort, "listen": "0.0.0.0", "protocol": "socks",
                "settings": ["auth": "password", "accounts": [["user": lan.user, "pass": lan.password]], "udp": true],
                "sniffing": sniff,
            ])
        }
        let outbound: [String: Any] = [
            "tag": "proxy",
            "protocol": "hysteria",
            "settings": ["version": 2, "address": "127.0.0.1", "port": settings.relayLocalPort],
            "streamSettings": [
                "network": "hysteria",
                "hysteriaSettings": ["version": 2, "auth": secrets.hysteriaPassword],
                "security": "tls",
                "tlsSettings": [
                    "serverName": settings.sni,
                    "pinnedPeerCertSha256": secrets.certPin,
                    "alpn": ["h3"],
                ],
                "finalmask": [
                    "udp": [["type": "salamander", "settings": ["password": secrets.obfsPassword]]],
                    "quicParams": [
                        "congestion": "brutal",
                        "brutalUp": "\(settings.brutalUpMbps)mbps",
                        "brutalDown": "\(settings.brutalDownMbps)mbps",
                    ],
                ],
            ],
        ]
        var result: [String: Any] = [
            "log": ["loglevel": "warning"],
            "inbounds": inbounds,
            "outbounds": [outbound],
        ]
        func entries(_ input: String?) -> [String] {
            (input ?? "").split { $0.isWhitespace || $0 == "," }.map(String.init)
        }
        var domains = entries(settings.bypassDomains).map { $0.contains(":") ? $0 : "domain:" + $0 }
        var ips = entries(settings.bypassIPs)
        if settings.bypassIran == true { domains += ["domain:ir", "geosite:category-ir"] }
        if settings.bypassLocal == true {
            domains += ["domain:local", "domain:localhost", "domain:home.arpa", "regexp:^[^.]+$"]
            ips += ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8", "fc00::/7", "fe80::/10", "::1"]
        }
        var rules: [[String: Any]] = []
        if !domains.isEmpty { rules.append(["type": "field", "domain": domains, "outboundTag": "direct"]) }
        if !ips.isEmpty { rules.append(["type": "field", "ip": ips, "outboundTag": "direct"]) }
        if !rules.isEmpty {
            var direct: [String: Any] = ["tag": "direct", "protocol": "freedom"]
            if let interface = settings.directInterface {
                direct["streamSettings"] = ["sockopt": ["interface": interface]]
            }
            result["outbounds"] = [outbound, direct]
            result["routing"] = ["domainStrategy": "IPIfNonMatch", "rules": rules]
        }
        return result
    }

    static func json(secrets: ProfileSecrets, settings: TunnelSettings, lan: LAN?) throws -> Data {
        try JSONSerialization.data(withJSONObject: config(secrets: secrets, settings: settings, lan: lan),
                                   options: [.prettyPrinted, .sortedKeys])
    }

    static func writeTemp(_ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("veil", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = dir.appendingPathComponent("xray-\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }
}
