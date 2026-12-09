import Foundation

public struct ParamID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral,
    CodingKeyRepresentable
{
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    public static let shape: Self = "shape"
    public static let complexity: Self = "complexity"
    public static let speed: Self = "speed"
    public static let density: Self = "density"
    public static let fill: Self = "fill"
    public static let tilt: Self = "tilt"
    public static let edge: Self = "edge"
    public static let contrast: Self = "contrast"

    public static let react: Self = "react"
    public static let chaos: Self = "chaos"
    public static let trails: Self = "trails"
    public static let heat: Self = "heat"
    public static let brightness: Self = "brightness"
    public static let decay: Self = "decay"
}

public enum ParamCurve: String, Codable, Sendable {
    case linear, exponential, logarithmic, sCurve
}

public struct Param: Codable, Equatable, Sendable {
    public let id: ParamID
    public let name: String
    public let `default`: Float
    public let min: Float
    public let max: Float
    public let curve: ParamCurve
    /// Smoothing time in seconds.
    public let smoothing: Float

    public init(id: ParamID, name: String, default: Float, min: Float, max: Float,
                curve: ParamCurve = .linear, smoothing: Float = 0) {
        self.id = id
        self.name = name
        self.default = `default`
        self.min = min
        self.max = max
        self.curve = curve
        self.smoothing = smoothing
    }

    public func clamped(_ value: Float) -> Float {
        Swift.min(max, Swift.max(min, value))
    }
}

public enum ParamValue: Codable, Equatable, Sendable {
    case scalar(Float)
    case toggle(Bool)
    case choice(String)
}

public struct ModSlot: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case hit, follow }

    public var sourceID: String
    public var mode: Mode
    public var attackMS: Float
    public var releaseMS: Float
    public var amount: Float
    public var curve: ParamCurve
    public var quantizeToBeat: Bool

    public init(sourceID: String, mode: Mode = .follow, attackMS: Float = 0, releaseMS: Float = 0,
                amount: Float = 1, curve: ParamCurve = .linear, quantizeToBeat: Bool = false) {
        self.sourceID = sourceID
        self.mode = mode
        self.attackMS = attackMS
        self.releaseMS = releaseMS
        self.amount = amount
        self.curve = curve
        self.quantizeToBeat = quantizeToBeat
    }
}
