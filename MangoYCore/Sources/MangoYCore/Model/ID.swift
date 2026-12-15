import Foundation

/// 每类实体一个「幻影类型」，让 CanvasID / BlockID 在编译期就分得开（都是 UUID，混用是真实的坑）。
public protocol EntityKind {
    static var prefix: String { get }
}

public enum CanvasEntity: EntityKind { public static let prefix = "c" }
public enum BlockEntity: EntityKind { public static let prefix = "b" }
public enum SourceEntity: EntityKind { public static let prefix = "s" }
public enum RelationEntity: EntityKind { public static let prefix = "r" }
public enum TagEntity: EntityKind { public static let prefix = "t" }
public enum CanvasLinkEntity: EntityKind { public static let prefix = "l" }

public struct ID<K: EntityKind>: Hashable, Sendable, CustomStringConvertible {
    public let raw: UUID

    public init(raw: UUID = UUID()) {
        self.raw = raw
    }

    public var description: String {
        "\(K.prefix)_\(raw.uuidString.prefix(8).lowercased())"
    }
}

extension ID: Codable {
    public init(from decoder: Decoder) throws {
        raw = try decoder.singleValueContainer().decode(UUID.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
}

public typealias CanvasID = ID<CanvasEntity>
public typealias BlockID = ID<BlockEntity>
public typealias SourceID = ID<SourceEntity>
public typealias RelationID = ID<RelationEntity>
public typealias TagID = ID<TagEntity>
public typealias CanvasLinkID = ID<CanvasLinkEntity>
