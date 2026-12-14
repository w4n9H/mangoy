import Foundation

/// 谁发起的这次变更。P2 接 Agent 时**只加不改变语义**：Agent 只是另一个 origin 的写入者。
public enum Origin: Hashable, Sendable {
    case human
    case agent(session: UUID)
}

extension Origin: Codable {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "human" {
            self = .human
        } else if raw.hasPrefix("agent:") {
            let hex = String(raw.dropFirst("agent:".count))
            guard let uuid = UUID(uuidString: hex) else {
                throw DecodingError.dataCorruptedError(
                    in: try decoder.singleValueContainer(),
                    debugDescription: "origin 的 agent session 不是合法 UUID: \(raw)"
                )
            }
            self = .agent(session: uuid)
        } else {
            throw DecodingError.dataCorruptedError(
                in: try decoder.singleValueContainer(),
                debugDescription: "未知 origin: \(raw)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .human:
            try c.encode("human")
        case .agent(let session):
            try c.encode("agent:\(session.uuidString)")
        }
    }
}
