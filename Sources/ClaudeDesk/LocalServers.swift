import Darwin
import Foundation

/// MCP servers that run on this Mac and are reached over HTTP (`"url": "http://127.0.0.1:8770/…"` in
/// ~/.claude.json). At login they start together with the app; a session resumed before they answer retries
/// three times, then shows them all as failed. So the app waits for them before it resumes sessions.
enum LocalServers {
    /// Ports of the user-level MCP servers on this Mac.
    static func ports(config: Data) -> Set<UInt16> {
        let root = (try? JSONSerialization.jsonObject(with: config)) as? [String: Any]
        let servers = root?["mcpServers"] as? [String: Any] ?? [:]
        return Set(servers.values.compactMap { server in
            guard let text = (server as? [String: Any])?["url"] as? String, let url = URL(string: text),
                  ["127.0.0.1", "localhost"].contains(url.host ?? "") else { return nil }
            return UInt16(exactly: url.port ?? (url.scheme == "https" ? 443 : 80))
        })
    }

    static func isUp(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    /// Returns once every port answers, or after `limit` seconds (a server that is really down must not
    /// keep the tabs away).
    static func waitUntilUp(_ ports: Set<UInt16>, limit: TimeInterval) async {
        let end = Date().addingTimeInterval(limit)
        while !ports.allSatisfy(isUp), Date() < end { try? await Task.sleep(nanoseconds: 500_000_000) }
    }
}
