import Foundation

public enum AuthType: String, Sendable, Codable, CaseIterable, Identifiable {
    case password
    case key
    case agent

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .password: "Password"
        case .key: "SSH Key"
        case .agent: "SSH Agent"
        }
    }
}

/// Color label for a server. Production servers usually get `.red`.
public enum ColorTag: String, Sendable, Codable, CaseIterable, Identifiable {
    case none, red, orange, yellow, green, blue, purple, gray

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}
