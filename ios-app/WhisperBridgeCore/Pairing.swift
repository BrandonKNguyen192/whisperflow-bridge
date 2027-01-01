import Foundation

/// Swift port of the Android `Pairing` parser.
public enum Pairing {
    public struct Parsed: Equatable {
        public let host: String
        public let port: Int
        public let token: String
        public let name: String
        /// `transport=bluetooth` links come from the Mac's WhisperBridge Bluetooth
        /// helper; links without it (the receiver's QR) stay network profiles.
        public let transport: Transport

        public init(host: String, port: Int, token: String, name: String = "", transport: Transport = .network) {
            self.host = host
            self.port = port
            self.token = token
            self.name = name
            self.transport = transport
        }
    }

    /// True for the Tailscale CGNAT range 100.64.0.0/10.
    public static func isTailscale(_ host: String) -> Bool {
        let parts = host.split(separator: ".")
        guard parts.count == 4,
              let a = Int(parts[0]),
              let b = Int(parts[1]) else { return false }
        return a == 100 && (64...127).contains(b)
    }

    public static func label(for host: String, suggestedName: String = "") -> String {
        let cleaned = suggestedName
            .filter { $0.isLetter || $0.isNumber || " -_.".contains($0) }
            .trimmingCharacters(in: .whitespaces)
        if !cleaned.isEmpty {
            return String(cleaned.prefix(24))
        }
        return isTailscale(host) ? "Tailscale" : "MacBook Pro"
    }

    public static func parse(_ text: String) -> Parsed? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            let queryItems = URLComponents(string: trimmed)?.queryItems ?? []
            func item(_ name: String) -> String? {
                queryItems.first(where: { $0.name == name })?.value
            }
            switch scheme {
            case "whisperbridge":
                guard url.host?.lowercased() == "pair" else { return nil }
                if let raw = item("port"), !(1...65535).contains(Int(raw) ?? 0) { return nil }
                if item("transport")?.lowercased() == "bluetooth" {
                    guard let token = item("token"), !token.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                    // Bluetooth needs no host; it finds the Mac by its service UUID.
                    return Parsed(
                        host: item("host")?.trimmingCharacters(in: .whitespaces) ?? "",
                        port: item("port").flatMap(Int.init) ?? 9877,
                        token: token,
                        name: item("name") ?? "",
                        transport: .bluetooth
                    )
                }
                guard let host = item("host")?.trimmingCharacters(in: .whitespaces),
                      !host.isEmpty else { return nil }
                return Parsed(
                    host: host,
                    port: item("port").flatMap(Int.init) ?? 9877,
                    token: item("token") ?? "",
                    name: item("name") ?? ""
                )
            case "http", "https":
                guard let host = url.host?.trimmingCharacters(in: .whitespaces),
                      !host.isEmpty else { return nil }
                return Parsed(
                    host: host,
                    port: url.port ?? 9877,
                    token: item("token") ?? "",
                    name: item("name") ?? ""
                )
            default:
                break
            }
        }

        // Bare "host:port" fallback.
        if trimmed.contains(":") && !trimmed.contains(" ") {
            let host = String(trimmed.prefix(while: { $0 != ":" }))
            let portPart = trimmed.split(separator: ":").dropFirst().first ?? ""
            if !host.isEmpty {
                return Parsed(host: host, port: Int(portPart) ?? 9877, token: "")
            }
        }
        return nil
    }
}
