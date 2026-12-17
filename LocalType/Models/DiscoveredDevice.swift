import Foundation

struct DiscoveredDevice: Identifiable, Codable, Equatable, Hashable {
    nonisolated static let defaultPort = 8765

    let id: String
    var name: String
    var ip: String
    var port: Int = defaultPort
    var os: String?
    var alias: String?
    var discoveredAt: Date
    var isOnline: Bool = true

    nonisolated init(
        id: String,
        name: String,
        ip: String,
        port: Int = defaultPort,
        os: String? = nil,
        alias: String? = nil,
        discoveredAt: Date,
        isOnline: Bool = true
    ) {
        self.id = id
        self.name = name
        self.ip = ip
        self.port = port
        self.os = os
        self.alias = alias
        self.discoveredAt = discoveredAt
        self.isOnline = isOnline
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        ip = try container.decode(String.self, forKey: .ip)
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? Self.defaultPort
        os = try container.decodeIfPresent(String.self, forKey: .os)
        alias = try container.decodeIfPresent(String.self, forKey: .alias)
        discoveredAt = try container.decode(Date.self, forKey: .discoveredAt)
        isOnline = try container.decodeIfPresent(Bool.self, forKey: .isOnline) ?? true
    }

    var displayName: String {
        let base = alias ?? name
        if let range = base.range(of: " (") {
            return String(base[..<range.lowerBound])
        }
        if let range = base.range(of: "(") {
            return String(base[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return base
    }

    var addressLabel: String {
        port == Self.defaultPort ? ip : "\(ip):\(port)"
    }
}
